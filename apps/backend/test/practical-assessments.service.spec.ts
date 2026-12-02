import { Test, TestingModule } from '@nestjs/testing';
import { BadRequestException, ConflictException, HttpException, Logger, NotFoundException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { AssignOfflineDto } from 'src/practical-assessments/dto/assign-offline.dto';
import { EditAssessmentDto } from 'src/practical-assessments/dto/edit-assessment.dto';
import { UpdateAssessmentTimesDto } from 'src/practical-assessments/dto/update-assessment-times.dto';
import { GUARDS_METADATA } from '@nestjs/common/constants';
import { Reflector } from '@nestjs/core';
import { ROLES_KEY } from 'src/auth/decorators/roles.decorator';
import { JwtAuthGuard } from 'src/auth/guards/jwt-auth.guard';
import { RolesGuard } from 'src/auth/guards/roles.guard';
import { PracticalAssessmentsController } from 'src/practical-assessments/practical-assessments.controller';
import {
  PracticalAssessmentsService,
  normalizeObservation,
} from 'src/practical-assessments/practical-assessments.service';
import { PrismaService } from 'src/prisma/prisma.service';
import { StorageService } from 'src/storage/storage.service';
import {
  calculateCategoryScore,
  calculateOverallScore,
  getApprovalStatus,
  JwtPayload,
  ASSESSMENT_OBSERVATION_MAX_LENGTH,
  UserRole,
} from '@simtc/shared-types';

const mockPrisma = {
  practicalAssessment: { findUnique: jest.fn(), create: jest.fn(), update: jest.fn(), findUniqueOrThrow: jest.fn() },
  trainingParticipant: {
    findMany: jest.fn(),
    findUnique: jest.fn(),
    findUniqueOrThrow: jest.fn(),
    update: jest.fn(),
    updateMany: jest.fn(),
  },
  assessmentItem: { deleteMany: jest.fn() },
  assessmentCategory: { findMany: jest.fn() },
  $transaction: jest.fn(),
};

describe('PracticalAssessmentsService', () => {
  let service: PracticalAssessmentsService;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      providers: [
        PracticalAssessmentsService,
        { provide: PrismaService, useValue: mockPrisma },
        { provide: StorageService, useValue: { delete: jest.fn() } },
      ],
    }).compile();

    service = module.get<PracticalAssessmentsService>(PracticalAssessmentsService);
    jest.clearAllMocks();
  });

  describe('normalizeObservation', () => {
    it.each([[null], [undefined], [42], [{}], ['   ']])('%p vira null', (raw) => {
      expect(normalizeObservation(raw)).toBeNull();
    });
    it('faz trim', () => expect(normalizeObservation('  texto  ')).toBe('texto'));
    it('normaliza CRLF', () =>
      expect(normalizeObservation('a' + String.fromCharCode(13, 10) + 'b')).toBe('a' + String.fromCharCode(10) + 'b'));
    it('trunca em vez de lancar', () => {
      const out = normalizeObservation('x'.repeat(600));
      expect(out).toHaveLength(ASSESSMENT_OBSERVATION_MAX_LENGTH);
    });
  });

  // ─── Funções de scoring (lógica pura) ────────────────────────────────────

  describe('calculateCategoryScore', () => {
    it('retorna 100 se não há infrações cadastradas na categoria', () => {
      expect(calculateCategoryScore([], 0)).toBe(100);
    });

    it('retorna 100 se há infrações cadastradas mas nenhuma foi marcada', () => {
      expect(calculateCategoryScore([], 5)).toBe(100);
    });

    it('desconta proporcionalmente ao número de infrações da categoria', () => {
      // 5 infrações no tópico → cada uma vale 20%. Uma nota M (peso máximo) desconta os 20% inteiros.
      expect(calculateCategoryScore([5], 5)).toBe(80);
    });

    it('nota B desconta apenas 1/5 do peso máximo dentro da fatia da infração', () => {
      // 5 infrações no tópico → fatia de 20%. Nota B (peso 1 de 5) desconta 1/5 de 20% = 4%.
      expect(calculateCategoryScore([1], 5)).toBe(96);
    });

    it('não vai abaixo de 0', () => {
      expect(calculateCategoryScore([5, 5, 5], 3)).toBe(0);
    });
  });

  describe('calculateOverallScore', () => {
    it('retorna 100 se não há categorias', () => {
      expect(calculateOverallScore([])).toBe(100);
    });

    it('retorna média das categorias', () => {
      expect(calculateOverallScore([80, 60])).toBe(70);
    });

    it('retorna valor único se só uma categoria', () => {
      expect(calculateOverallScore([85])).toBe(85);
    });
  });

  describe('getApprovalStatus', () => {
    it('retorna APROVADO se score >= 70', () => {
      expect(getApprovalStatus(70)).toBe('APROVADO');
      expect(getApprovalStatus(85)).toBe('APROVADO');
      expect(getApprovalStatus(100)).toBe('APROVADO');
    });

    it('retorna NAO_RECOMENDADO se score < 70', () => {
      expect(getApprovalStatus(69)).toBe('NAO_RECOMENDADO');
      expect(getApprovalStatus(0)).toBe('NAO_RECOMENDADO');
    });
  });

  // ─── assignParticipants ──────────────────────────────────────────────────

  describe('assignParticipants', () => {
    /** Um participante, na sessão em andamento e com parte prática, a menos
     * que o teste diga outra coisa. */
    const record = (overrides: Record<string, unknown> = {}) => ({
      id: 'tp-1',
      status: 'PENDENTE',
      assignedConsultantId: null,
      participationType: 'TEORICA_E_PRATICA',
      training: { status: 'EM_ANDAMENTO' },
      ...overrides,
    });

    /** O cliente da transação: a gravação condicional acontece nele. */
    const tx = { trainingParticipant: { updateMany: jest.fn() } };

    beforeEach(() => {
      tx.trainingParticipant.updateMany.mockReset();
      mockPrisma.$transaction.mockImplementation((fn: (t: unknown) => unknown) => fn(tx));
    });

    it('lança ConflictException se algum participante não existe', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([record()]);
      await expect(
        service.assignParticipants({ participantIds: ['tp-1', 'tp-2'] }, 'consultant-1'),
      ).rejects.toThrow(ConflictException);
    });

    it('lança ConflictException se participante já atribuído a outro consultor', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        record({ status: 'EM_AVALIACAO', assignedConsultantId: 'outro-consultor' }),
      ]);
      await expect(
        service.assignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor'),
      ).rejects.toThrow(ConflictException);
    });

    it('atribui participantes ao consultor corretamente, com a condição na própria gravação', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([record(), record({ id: 'tp-2' })]);
      tx.trainingParticipant.updateMany.mockResolvedValue({ count: 2 });

      const result = await service.assignParticipants(
        { participantIds: ['tp-1', 'tp-2'] },
        'consultant-1',
      );

      expect(result).toEqual({ assigned: 2 });
      expect(mockPrisma.trainingParticipant.findMany).toHaveBeenCalledWith({
        where: { id: { in: ['tp-1', 'tp-2'] } },
        include: { training: { select: { status: true } } },
      });
      expect(tx.trainingParticipant.updateMany).toHaveBeenCalledWith({
        where: {
          id: { in: ['tp-1', 'tp-2'] },
          status: { not: 'APROVADO' },
          OR: [{ status: { not: 'EM_AVALIACAO' } }, { assignedConsultantId: 'consultant-1' }],
        },
        data: { assignedConsultantId: 'consultant-1', status: 'EM_AVALIACAO' },
      });
    });

    it('permite reatribuir participante ao mesmo consultor', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        record({ status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor' }),
      ]);
      tx.trainingParticipant.updateMany.mockResolvedValue({ count: 1 });

      const result = await service.assignParticipants(
        { participantIds: ['tp-1'] },
        'meu-consultor',
      );
      expect(result).toEqual({ assigned: 1 });
    });

    describe('o servidor confere as regras das telas (Fase 8D-1)', () => {
      it.each([['PLANEJADO'], ['CONCLUIDO'], ['CANCELADO']])(
        'sessão %s: recusa, sem gravar nada',
        async (status) => {
          mockPrisma.trainingParticipant.findMany.mockResolvedValue([
            record({ training: { status } }),
          ]);

          await expect(
            service.assignParticipants({ participantIds: ['tp-1'] }, 'consultant-1'),
          ).rejects.toThrow('Só dá para atribuir participantes com o treinamento em andamento');
          expect(mockPrisma.$transaction).not.toHaveBeenCalled();
        },
      );

      it('"Somente teórica": recusa, sem gravar nada', async () => {
        mockPrisma.trainingParticipant.findMany.mockResolvedValue([
          record({ participationType: 'SOMENTE_TEORICA' }),
        ]);

        await expect(
          service.assignParticipants({ participantIds: ['tp-1'] }, 'consultant-1'),
        ).rejects.toThrow('Participantes somente da parte teórica não têm avaliação prática');
        expect(mockPrisma.$transaction).not.toHaveBeenCalled();
      });

      it('outro aparelho atribuiu no meio do caminho: a gravação não pega todos e recusa '
        + '(a transação desfaz o que pegou)', async () => {
        mockPrisma.trainingParticipant.findMany.mockResolvedValue([record(), record({ id: 'tp-2' })]);
        tx.trainingParticipant.updateMany.mockResolvedValue({ count: 1 });

        await expect(
          service.assignParticipants({ participantIds: ['tp-1', 'tp-2'] }, 'consultant-1'),
        ).rejects.toThrow('Um ou mais participantes já estão em avaliação com outro consultor');
      });

      it('ids repetidos no pedido contam uma vez só', async () => {
        mockPrisma.trainingParticipant.findMany.mockResolvedValue([record()]);
        tx.trainingParticipant.updateMany.mockResolvedValue({ count: 1 });

        const result = await service.assignParticipants(
          { participantIds: ['tp-1', 'tp-1'] },
          'consultant-1',
        );

        expect(result).toEqual({ assigned: 1 });
        expect(mockPrisma.trainingParticipant.findMany).toHaveBeenCalledWith(
          expect.objectContaining({ where: { id: { in: ['tp-1'] } } }),
        );
      });
    });
  });

  // ─── assignOffline ───────────────────────────────────────────────────────

  describe('assignOffline (atribuição offline, 01/12/2026)', () => {
    const ME = 'consultant-1';
    const SEEN = '2026-11-20T13:05:00.123Z';

    /** Um participante livre, sem avaliação, na sessão em andamento. */
    const participant = (overrides: Record<string, unknown> = {}) => ({
      status: 'PENDENTE',
      assignedConsultantId: null,
      participationType: 'TEORICA_E_PRATICA',
      training: { status: 'EM_ANDAMENTO' },
      assessment: null,
      ...overrides,
    });

    /** Já avaliado e não recomendado, com a avaliação que o aparelho viu. */
    const notRecommended = (overrides: Record<string, unknown> = {}) =>
      participant({
        status: 'NAO_RECOMENDADO',
        assessment: { startTime: new Date(SEEN) },
        ...overrides,
      });

    const tx = { trainingParticipant: { findUnique: jest.fn(), updateMany: jest.fn() } };

    beforeEach(() => {
      tx.trainingParticipant.findUnique.mockReset();
      tx.trainingParticipant.updateMany.mockReset().mockResolvedValue({ count: 1 });
      mockPrisma.$transaction.mockImplementation((fn: (t: unknown) => unknown) => fn(tx));
    });

    const claim = (knownAssessmentStartTime?: string | null, participantId = 'tp-1') =>
      service.assignOffline({ claims: [{ participantId, knownAssessmentStartTime }] }, ME);

    const expectRefused = async (
      pending: ReturnType<typeof claim>,
      code: string,
      error: string,
    ) => {
      expect(await pending).toEqual([{ participantId: 'tp-1', status: 'rejected', code, error }]);
    };

    const TAKEN = 'Outro consultor ficou com este participante antes de a sua atribuição chegar.';
    const ASSESSED =
      'Este participante foi avaliado por outro consultor enquanto você estava sem internet.';

    it('participante que não existe: NOT_FOUND, sem gravar', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(null);
      await expectRefused(claim(null), 'NOT_FOUND', 'Participante não encontrado.');
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it('já em avaliação comigo (reenvio): aceita sem gravar, mesmo numa sessão cancelada', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(
        participant({
          status: 'EM_AVALIACAO',
          assignedConsultantId: ME,
          training: { status: 'CANCELADO' },
        }),
      );
      expect(await claim(null)).toEqual([{ participantId: 'tp-1', status: 'fulfilled' }]);
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it('"Somente teórica": NOT_ASSESSABLE, sem gravar', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(
        participant({ participationType: 'SOMENTE_TEORICA' }),
      );
      await expectRefused(
        claim(null),
        'NOT_ASSESSABLE',
        'Este participante não tem avaliação prática.',
      );
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it.each([['PLANEJADO'], ['CANCELADO']])(
      'sessão %s: SESSION_CLOSED, sem gravar',
      async (status) => {
        tx.trainingParticipant.findUnique.mockResolvedValue(participant({ training: { status } }));
        await expectRefused(
          claim(null),
          'SESSION_CLOSED',
          'Este treinamento não aceita mais avaliações.',
        );
        expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
      },
    );

    it('sessão CONCLUIDO: aceita (o ADMIN concluiu antes de a reserva chegar)', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(
        participant({ training: { status: 'CONCLUIDO' } }),
      );
      expect(await claim(null)).toEqual([{ participantId: 'tp-1', status: 'fulfilled' }]);
      expect(tx.trainingParticipant.updateMany).toHaveBeenCalledTimes(1);
    });

    it('em avaliação com outro consultor: TAKEN, sem gravar', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(
        participant({ status: 'EM_AVALIACAO', assignedConsultantId: 'outro' }),
      );
      await expectRefused(claim(null), 'TAKEN', TAKEN);
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it('aprovado: ALREADY_ASSESSED, mesmo com a avaliação vista igual', async () => {
      tx.trainingParticipant.findUnique.mockResolvedValue(notRecommended({ status: 'APROVADO' }));
      await expectRefused(claim(SEEN), 'ALREADY_ASSESSED', ASSESSED);
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it.each<[string, unknown, string | null | undefined]>([
      ['1 ms diferente', notRecommended(), '2026-11-20T13:05:00.124Z'],
      ['o aparelho não viu avaliação (null) e existe uma', notRecommended(), null],
      ['o aparelho não viu avaliação (ausente) e existe uma', notRecommended(), undefined],
      ['o aparelho viu uma avaliação e não existe mais', participant(), SEEN],
    ])('avaliação diferente da vista (%s): ALREADY_ASSESSED, sem gravar', async (_n, row, known) => {
      tx.trainingParticipant.findUnique.mockResolvedValue(row);
      await expectRefused(claim(known), 'ALREADY_ASSESSED', ASSESSED);
      expect(tx.trainingParticipant.updateMany).not.toHaveBeenCalled();
    });

    it.each([[null], [undefined]])(
      'pendente sem avaliação (known %p): grava com a condição de continuar sem avaliação',
      async (known) => {
        tx.trainingParticipant.findUnique.mockResolvedValue(participant());

        expect(await claim(known)).toEqual([{ participantId: 'tp-1', status: 'fulfilled' }]);
        expect(tx.trainingParticipant.updateMany).toHaveBeenCalledWith({
          where: {
            id: 'tp-1',
            status: 'PENDENTE',
            assignedConsultantId: null,
            training: { status: { in: ['EM_ANDAMENTO', 'CONCLUIDO'] } },
            assessment: { is: null },
          },
          data: { status: 'EM_AVALIACAO', assignedConsultantId: ME },
        });
      },
    );

    it.each([[SEEN], ['2026-11-20T10:05:00.123-03:00']])(
      'reavaliação com a avaliação vista igual (%s): grava com a condição de ser a mesma',
      async (known) => {
        tx.trainingParticipant.findUnique.mockResolvedValue(notRecommended());

        expect(await claim(known)).toEqual([{ participantId: 'tp-1', status: 'fulfilled' }]);
        expect(tx.trainingParticipant.updateMany).toHaveBeenCalledWith({
          where: {
            id: 'tp-1',
            status: 'NAO_RECOMENDADO',
            assignedConsultantId: null,
            training: { status: { in: ['EM_ANDAMENTO', 'CONCLUIDO'] } },
            assessment: { is: { startTime: new Date(SEEN) } },
          },
          data: { status: 'EM_AVALIACAO', assignedConsultantId: ME },
        });
      },
    );

    it.each([
      ['para outro consultor', { status: 'EM_AVALIACAO', assignedConsultantId: 'outro' }],
      ['e o participante foi avaliado', { status: 'APROVADO', assignedConsultantId: null }],
    ])('perdeu a corrida na gravação %s (count 0): TAKEN', async (_name, after) => {
      tx.trainingParticipant.findUnique
        .mockResolvedValueOnce(participant())
        .mockResolvedValueOnce(after);
      tx.trainingParticipant.updateMany.mockResolvedValue({ count: 0 });
      await expectRefused(claim(null), 'TAKEN', TAKEN);
    });

    it('perdeu a corrida para um reenvio do próprio consultor: aceita', async () => {
      tx.trainingParticipant.findUnique
        .mockResolvedValueOnce(participant())
        .mockResolvedValueOnce({ status: 'EM_AVALIACAO', assignedConsultantId: ME });
      tx.trainingParticipant.updateMany.mockResolvedValue({ count: 0 });
      expect(await claim(null)).toEqual([{ participantId: 'tp-1', status: 'fulfilled' }]);
    });

    it.each([
      ['"Somente teórica" antes da sessão', { participationType: 'SOMENTE_TEORICA' }, 'NOT_ASSESSABLE'],
      [
        'sessão antes do outro consultor',
        { status: 'EM_AVALIACAO', assignedConsultantId: 'outro' },
        'SESSION_CLOSED',
      ],
    ])('ordem das regras numa sessão cancelada: %s', async (_name, overrides, code) => {
      tx.trainingParticipant.findUnique.mockResolvedValue(
        participant({ training: { status: 'CANCELADO' }, ...overrides }),
      );
      expect((await claim(null))[0].code).toBe(code);
    });

    it('lote misto: um resultado por item, na ordem do pedido; id repetido conta uma vez', async () => {
      const rows: Record<string, unknown> = {
        'tp-1': participant(),
        'tp-2': participant({ status: 'EM_AVALIACAO', assignedConsultantId: 'outro' }),
      };
      tx.trainingParticipant.findUnique.mockImplementation(({ where }) =>
        Promise.resolve(rows[where.id] ?? null),
      );
      mockPrisma.$transaction.mockClear();

      const results = await service.assignOffline(
        {
          claims: [
            { participantId: 'tp-2' },
            { participantId: 'tp-1', knownAssessmentStartTime: null },
            { participantId: 'tp-1', knownAssessmentStartTime: SEEN },
            { participantId: 'tp-3' },
          ],
        },
        ME,
      );

      expect(results.map((r) => [r.participantId, r.status, r.code])).toEqual([
        ['tp-2', 'rejected', 'TAKEN'],
        ['tp-1', 'fulfilled', undefined],
        ['tp-3', 'rejected', 'NOT_FOUND'],
      ]);
      expect(tx.trainingParticipant.updateMany).toHaveBeenCalledTimes(1);
      // Cada item na própria transação: a recusa de um não desfaz o outro.
      expect(mockPrisma.$transaction).toHaveBeenCalledTimes(3);
    });

    it('erro inesperado num item: some da resposta, os outros seguem e o repetido não é refeito', async () => {
      tx.trainingParticipant.findUnique.mockImplementation(({ where }) =>
        where.id === 'tp-2'
          ? Promise.reject(new Error('conexão caiu'))
          : Promise.resolve(participant()),
      );
      mockPrisma.$transaction.mockClear();
      const logSpy = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);

      const results = await service.assignOffline(
        {
          claims: [
            { participantId: 'tp-1' },
            { participantId: 'tp-2' },
            { participantId: 'tp-2' },
            { participantId: 'tp-3' },
          ],
        },
        ME,
      );

      expect(results.map((r) => [r.participantId, r.status])).toEqual([
        ['tp-1', 'fulfilled'],
        ['tp-3', 'fulfilled'],
      ]);
      expect(mockPrisma.$transaction).toHaveBeenCalledTimes(3);
      expect(logSpy).toHaveBeenCalledTimes(1);
      expect(JSON.stringify(logSpy.mock.calls[0])).toContain('tp-2');
      logSpy.mockRestore();
    });

    it('usuário sem perfil de consultor: recusa o pedido inteiro', async () => {
      const prisma = { user: { findUnique: jest.fn().mockResolvedValue({ consultantId: null }) } };
      const semPerfil = new PracticalAssessmentsService(prisma as unknown as PrismaService, {} as StorageService);
      await expect(
        semPerfil.assignOffline({ claims: [{ participantId: 'tp-1' }] }, undefined, 'user-admin'),
      ).rejects.toThrow(ConflictException);
    });
  });

  // ─── unassignParticipants ────────────────────────────────────────────────

  describe('unassignParticipants', () => {
    /** O cliente da transação: cada liberação é uma gravação condicional nele. */
    const tx = { trainingParticipant: { updateMany: jest.fn() } };

    beforeEach(() => {
      tx.trainingParticipant.updateMany.mockReset();
      tx.trainingParticipant.updateMany.mockResolvedValue({ count: 1 });
      mockPrisma.$transaction.mockImplementation((fn: (t: unknown) => unknown) => fn(tx));
    });

    it('lança ConflictException se algum participante não existe', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: null },
      ]);
      await expect(
        service.unassignParticipants({ participantIds: ['tp-1', 'tp-2'] }, 'meu-consultor'),
      ).rejects.toThrow(ConflictException);
      expect(mockPrisma.$transaction).not.toHaveBeenCalled();
    });

    it('lança ConflictException se o participante não está em avaliação com quem pediu', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'outro-consultor', assessment: null },
      ]);
      await expect(
        service.unassignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor'),
      ).rejects.toThrow('Um ou mais participantes não estão atribuídos a você');

      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'PENDENTE', assignedConsultantId: null, assessment: null },
      ]);
      await expect(
        service.unassignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor'),
      ).rejects.toThrow(ConflictException);
      expect(mockPrisma.$transaction).not.toHaveBeenCalled();
    });

    it('libera a atribuição e devolve o status anterior: Pendente sem avaliação, o da nota numa reavaliação', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: null },
        { id: 'tp-2', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: { score: 62.5 } },
      ]);

      const result = await service.unassignParticipants(
        { participantIds: ['tp-1', 'tp-2'] },
        'meu-consultor',
      );

      expect(result).toEqual({ unassigned: 2 });
      expect(mockPrisma.trainingParticipant.findMany).toHaveBeenCalledWith({
        where: { id: { in: ['tp-1', 'tp-2'] } },
        include: { assessment: { select: { score: true } } },
      });
      expect(tx.trainingParticipant.updateMany.mock.calls).toEqual([
        [{
          where: { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor' },
          data: { assignedConsultantId: null, status: 'PENDENTE' },
        }],
        [{
          where: { id: 'tp-2', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor' },
          data: { assignedConsultantId: null, status: 'NAO_RECOMENDADO' },
        }],
      ]);
    });

    it('nota zero é avaliação anterior: o participante volta a Não recomendado, não a Pendente', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: { score: 0 } },
      ]);

      const result = await service.unassignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor');

      expect(result).toEqual({ unassigned: 1 });
      expect(tx.trainingParticipant.updateMany).toHaveBeenCalledWith({
        where: { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor' },
        data: { assignedConsultantId: null, status: 'NAO_RECOMENDADO' },
      });
    });

    it('ADMIN libera participante que está com outro consultor, sem precisar de perfil de consultor', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'outro-consultor', assessment: null },
        { id: 'tp-2', status: 'EM_AVALIACAO', assignedConsultantId: 'mais-um', assessment: { score: 90 } },
      ]);

      // Sem `consultantId` no token: só o papel. Se o serviço fosse procurar o
      // perfil de consultor do usuário, o mock (que não tem `user`) estouraria.
      const result = await service.unassignParticipants(
        { participantIds: ['tp-1', 'tp-2'] },
        undefined,
        'user-admin',
        'ADMIN',
      );

      expect(result).toEqual({ unassigned: 2 });
      expect(tx.trainingParticipant.updateMany.mock.calls).toEqual([
        [{
          where: { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'outro-consultor' },
          data: { assignedConsultantId: null, status: 'PENDENTE' },
        }],
        [{
          where: { id: 'tp-2', status: 'EM_AVALIACAO', assignedConsultantId: 'mais-um' },
          data: { assignedConsultantId: null, status: 'APROVADO' },
        }],
      ]);
    });

    it('ADMIN: quem não está em avaliação não tem o que liberar', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'PENDENTE', assignedConsultantId: null, assessment: null },
      ]);

      await expect(
        service.unassignParticipants({ participantIds: ['tp-1'] }, undefined, 'user-admin', 'ADMIN'),
      ).rejects.toThrow('Um ou mais participantes não estão em avaliação');
      expect(mockPrisma.$transaction).not.toHaveBeenCalled();
    });

    it('o papel de consultor não libera participante de outro consultor', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'outro-consultor', assessment: null },
      ]);

      await expect(
        service.unassignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor', 'user-1', 'CONSULTANT'),
      ).rejects.toThrow('Um ou mais participantes não estão atribuídos a você');
      expect(mockPrisma.$transaction).not.toHaveBeenCalled();
    });

    describe('corridas e pedidos repetidos (Fase 8D-1)', () => {
      it('o participante mudou ou sumiu no meio do caminho: 409, e não 500 '
        + '(a transação desfaz o que já liberou)', async () => {
        mockPrisma.trainingParticipant.findMany.mockResolvedValue([
          { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: null },
        ]);
        tx.trainingParticipant.updateMany.mockResolvedValue({ count: 0 });

        await expect(
          service.unassignParticipants({ participantIds: ['tp-1'] }, 'meu-consultor'),
        ).rejects.toThrow('Um ou mais participantes mudaram de situação. Atualize a lista e tente de novo.');
      });

      it('ids repetidos no pedido contam uma vez só, sem recusa enganosa', async () => {
        mockPrisma.trainingParticipant.findMany.mockResolvedValue([
          { id: 'tp-1', status: 'EM_AVALIACAO', assignedConsultantId: 'meu-consultor', assessment: null },
        ]);

        const result = await service.unassignParticipants(
          { participantIds: ['tp-1', 'tp-1'] },
          'meu-consultor',
        );

        expect(result).toEqual({ unassigned: 1 });
        expect(tx.trainingParticipant.updateMany).toHaveBeenCalledTimes(1);
      });
    });
  });

  // ─── syncFromMobile ──────────────────────────────────────────────────────

  describe('syncFromMobile', () => {
    const dto = {
      trainingParticipantId: 'tp-1',
      date: '2026-09-17',
      startTime: '2026-09-17T10:00:00.000Z',
      endTime: '2026-09-17T10:30:00.000Z',
      items: [],
    };

    beforeEach(() => {
      mockPrisma.assessmentCategory.findMany.mockResolvedValue([]);
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue({
        training: { courseId: 'course-1' },
      });
      // A transação interativa roda com o próprio mock no papel do `tx`.
      mockPrisma.$transaction.mockImplementation((fn: (tx: unknown) => unknown) => fn(mockPrisma));
      // Quem envia está com o participante: é o caso de todo envio normal.
      mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
        status: 'EM_AVALIACAO',
        assignedConsultantId: 'consultant-1',
      });
    });

    it('sincroniza uma avaliação nova com sucesso', async () => {
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
      mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', revision: 0, items: [] });

      const result = await service.syncFromMobile([dto], 'consultant-1');

      expect(result).toEqual([
        { trainingParticipantId: 'tp-1', status: 'fulfilled', assessmentId: 'assess-1', revision: 0 },
      ]);
    });

    describe('revision da avaliação (edição de avaliação concluída, 01/12/2026)', () => {
      it('a reavaliação sobe a revision em 1 e devolve a nova', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({ id: 'assess-1', revision: 2 });
        mockPrisma.assessmentItem.deleteMany.mockResolvedValue({ count: 2 });
        mockPrisma.practicalAssessment.update.mockResolvedValue({ id: 'assess-1', revision: 3, items: [] });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        const reevaluation = mockPrisma.practicalAssessment.update.mock.calls[0][0];
        expect(reevaluation.data.revision).toEqual({ increment: 1 });
        expect(result[0]).toMatchObject({ assessmentId: 'assess-1', revision: 3 });
      });

      it('o reenvio já aceito devolve o assessmentId e a revision atuais, sem gravar', async () => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
          status: 'APROVADO',
          assignedConsultantId: null,
        });
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({
          id: 'assess-1',
          consultantId: 'consultant-1',
          startTime: new Date(dto.startTime),
          revision: 4,
        });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([
          { trainingParticipantId: 'tp-1', status: 'fulfilled', assessmentId: 'assess-1', revision: 4 },
        ]);
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
        expect(mockPrisma.practicalAssessment.create).not.toHaveBeenCalled();
      });

      it('o item recusado continua sem assessmentId nem revision', async () => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
          status: 'EM_AVALIACAO',
          assignedConsultantId: 'outro-consultor',
        });
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result[0]).toMatchObject({ status: 'rejected' });
        expect(result[0]).not.toHaveProperty('assessmentId');
        expect(result[0]).not.toHaveProperty('revision');
      });
    });

    it('sincroniza também na reavaliação (registro existente)', async () => {
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue({ id: 'assess-1' });
      mockPrisma.assessmentItem.deleteMany.mockResolvedValue({ count: 2 });
      mockPrisma.practicalAssessment.update.mockResolvedValue({ id: 'assess-1', items: [] });

      const result = await service.syncFromMobile([dto], 'consultant-1');

      expect(result[0]).toMatchObject({ status: 'fulfilled' });
    });

    describe('observacao do instrutor', () => {
      it('primeira avaliacao: o create dos itens recebe a observacao', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

        await service.syncFromMobile(
          [{ ...dto, items: [{ infractionNoteId: 'n1', observation: 'texto' }] }],
          'consultant-1',
        );

        expect(mockPrisma.practicalAssessment.create.mock.calls[0][0].data.items.create).toEqual([
          { infractionNoteId: 'n1', observation: 'texto' },
        ]);
      });

      it('reavaliacao sem o campo: o create apos o deleteMany recebe observation null', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({ id: 'assess-1' });
        mockPrisma.assessmentItem.deleteMany.mockResolvedValue({ count: 1 });
        mockPrisma.practicalAssessment.update.mockResolvedValue({ id: 'assess-1', items: [] });

        await service.syncFromMobile(
          [{ ...dto, items: [{ infractionNoteId: 'n1' }] }],
          'consultant-1',
        );

        expect(mockPrisma.practicalAssessment.update.mock.calls[0][0].data.items.create).toEqual([
          { infractionNoteId: 'n1', observation: null },
        ]);
      });

      it('lote com observation nao-string e outro valido: ambos sincronizam', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

        const result = await service.syncFromMobile(
          [
            { ...dto, trainingParticipantId: 'tp-1', items: [{ infractionNoteId: 'n1', observation: 42 as any }] },
            { ...dto, trainingParticipantId: 'tp-2', items: [{ infractionNoteId: 'n2', observation: 'ok' }] },
          ],
          'consultant-1',
        );

        expect(result.map((r) => r.status)).toEqual(['fulfilled', 'fulfilled']);
        const created = mockPrisma.practicalAssessment.create.mock.calls.map(
          (c) => c[0].data.items.create[0].observation,
        );
        expect(created).toEqual([null, 'ok']);
      });
    });

    describe('numa transação só (Fase 8D-1)', () => {
      /** O cliente da transação, separado do `mockPrisma`: o que for gravado
       * fora dela aparece no `mockPrisma`. */
      const tx = {
        practicalAssessment: { create: jest.fn(), update: jest.fn() },
        assessmentItem: { deleteMany: jest.fn() },
        assessmentCategory: { findMany: jest.fn() },
        trainingParticipant: { update: jest.fn(), findUniqueOrThrow: jest.fn() },
      };

      beforeEach(() => {
        Object.values(tx).forEach((model) =>
          Object.values(model).forEach((fn) => fn.mockReset()),
        );
        tx.assessmentCategory.findMany.mockResolvedValue([]);
        tx.trainingParticipant.findUniqueOrThrow.mockResolvedValue({
          training: { courseId: 'course-1' },
        });
        mockPrisma.$transaction.mockImplementation((fn: (t: unknown) => unknown) => fn(tx));
      });

      it('a nota usa só os tópicos vinculados ao curso do treinamento', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        // Item marcado com M (5) em CV, que tem 2 infrações no curso; RR conta 100%.
        tx.practicalAssessment.create.mockResolvedValue({
          id: 'assess-1',
          items: [{ infractionNote: { deduction: 5, infraction: { category: { id: 'cv' } } } }],
        });
        tx.assessmentCategory.findMany.mockResolvedValueOnce([
          { id: 'cv', _count: { infractions: 2 } },
          { id: 'rr', _count: { infractions: 4 } },
        ]);

        await service.syncFromMobile([dto], 'consultant-1');

        expect(tx.assessmentCategory.findMany).toHaveBeenCalledWith(
          expect.objectContaining({ where: { courses: { some: { courseId: 'course-1' } } } }),
        );
        // CV = 100 - (5/5)*(100/2) = 50; RR = 100 → média 75
        expect(tx.practicalAssessment.update).toHaveBeenCalledWith({
          where: { id: 'assess-1' },
          data: { score: 75 },
        });
      });

      it('curso sem tópico vinculado cai em todos os tópicos', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        tx.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

        await service.syncFromMobile([dto], 'consultant-1');

        expect(tx.assessmentCategory.findMany).toHaveBeenCalledTimes(2);
        expect(tx.assessmentCategory.findMany.mock.calls[1][0]).not.toHaveProperty('where');
      });

      it('a reavaliação apaga os itens, regrava a avaliação e calcula a nota dentro dela', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({ id: 'assess-1' });
        tx.practicalAssessment.update.mockResolvedValue({ id: 'assess-1', items: [] });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result[0]).toMatchObject({ status: 'fulfilled' });
        expect(tx.assessmentItem.deleteMany).toHaveBeenCalledWith({ where: { assessmentId: 'assess-1' } });
        expect(tx.practicalAssessment.update).toHaveBeenCalledWith(
          expect.objectContaining({ data: expect.objectContaining({ score: null }) }),
        );
        expect(tx.practicalAssessment.update).toHaveBeenCalledWith({
          where: { id: 'assess-1' },
          data: { score: 100 },
        });
        expect(tx.trainingParticipant.update).toHaveBeenCalledWith({
          where: { id: 'tp-1' },
          data: { status: 'APROVADO', assignedConsultantId: null },
        });
        expect(mockPrisma.assessmentItem.deleteMany).not.toHaveBeenCalled();
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
        expect(mockPrisma.trainingParticipant.update).not.toHaveBeenCalled();
      });

      it('a primeira avaliação é criada e recebe a nota dentro dela', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        tx.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result[0]).toMatchObject({ status: 'fulfilled' });
        expect(tx.practicalAssessment.create).toHaveBeenCalled();
        expect(tx.trainingParticipant.update).toHaveBeenCalled();
        expect(mockPrisma.practicalAssessment.create).not.toHaveBeenCalled();
      });

      it('abre a transação esperando até 10 s por uma conexão, para a fila grande não ser recusada', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
        tx.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

        await service.syncFromMobile([dto], 'consultant-1');

        expect(mockPrisma.$transaction).toHaveBeenCalledWith(expect.any(Function), {
          maxWait: 10_000,
          timeout: 10_000,
        });
      });

      it('uma falha no meio recusa o item, e a nota não é gravada fora da transação', async () => {
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({ id: 'assess-1' });
        tx.practicalAssessment.update.mockRejectedValue(new Error('falha no banco'));

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([
          { trainingParticipantId: 'tp-1', status: 'rejected', error: 'falha no banco' },
        ]);
        expect(tx.trainingParticipant.update).not.toHaveBeenCalled();
        expect(mockPrisma.trainingParticipant.update).not.toHaveBeenCalled();
      });
    });

    it('aceita o envio de quem está com o participante sem olhar o status da sessão: '
      + 'a avaliação de campo não se perde se a sessão foi concluída antes do envio (Fase 8D-1)', async () => {
      // O mock não tem `trainingSession`: se o envio lesse a sessão, quebraria.
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
      mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

      const result = await service.syncFromMobile([dto], 'consultant-1');

      expect(result).toEqual([{ trainingParticipantId: 'tp-1', status: 'fulfilled', assessmentId: 'assess-1' }]);
    });

    it('devolve o erro para item rejeitado', async () => {
      mockPrisma.practicalAssessment.findUnique.mockRejectedValueOnce(new Error('falha no banco'));

      const result = await service.syncFromMobile([dto], 'consultant-1');

      expect(result).toEqual([
        { trainingParticipantId: 'tp-1', status: 'rejected', error: 'falha no banco' },
      ]);
    });

    // Só envia avaliação quem está com o participante (decisão 2 da Fase 6B do
    // app mobile): quem foi removido do treinamento, ou desatribuído pelo
    // ADMIN, não grava mais nada — nem por cima da avaliação de quem assumiu.
    describe('quem não está com o participante', () => {
      const refused = {
        trainingParticipantId: 'tp-1',
        status: 'rejected',
        error: 'Este participante não está mais em avaliação com você. A avaliação não foi registrada.',
        code: 'NOT_ASSIGNED',
      };

      it.each([
        ['foi liberado e voltou a Pendente', { status: 'PENDENTE', assignedConsultantId: null }],
        ['está em avaliação com outro consultor', { status: 'EM_AVALIACAO', assignedConsultantId: 'consultant-2' }],
        ['já foi avaliado por outro consultor', { status: 'APROVADO', assignedConsultantId: null }],
        ['está em avaliação sem consultor na linha', { status: 'EM_AVALIACAO', assignedConsultantId: null }],
        ['já tem nota, com o consultor ainda na linha', { status: 'APROVADO', assignedConsultantId: 'consultant-1' }],
      ])('%s: recusa com o código, sem gravar nada', async (_caso, participant) => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue(participant);
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([refused]);
        expect(mockPrisma.practicalAssessment.create).not.toHaveBeenCalled();
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
        expect(mockPrisma.assessmentItem.deleteMany).not.toHaveBeenCalled();
        expect(mockPrisma.$transaction).not.toHaveBeenCalled();
      });

      it('não sobrescreve a avaliação que outro consultor gravou depois', async () => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
          status: 'APROVADO',
          assignedConsultantId: null,
        });
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({
          id: 'assess-1',
          consultantId: 'consultant-2',
          startTime: new Date('2026-09-17T10:00:00.000Z'),
        });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([refused]);
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
        expect(mockPrisma.assessmentItem.deleteMany).not.toHaveBeenCalled();
      });

      it('reenvio da mesma avaliação (a resposta do primeiro envio se perdeu): aceita sem regravar', async () => {
        // O primeiro envio foi aceito: o participante já tem a nota e ficou sem consultor.
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
          status: 'APROVADO',
          assignedConsultantId: null,
        });
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({
          id: 'assess-1',
          consultantId: 'consultant-1',
          startTime: new Date('2026-09-17T10:00:00.000Z'),
        });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([{ trainingParticipantId: 'tp-1', status: 'fulfilled', assessmentId: 'assess-1' }]);
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
        expect(mockPrisma.assessmentItem.deleteMany).not.toHaveBeenCalled();
        expect(mockPrisma.$transaction).not.toHaveBeenCalled();
      });

      it('avaliação antiga do mesmo consultor, com outra hora de início, não conta como reenvio', async () => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
          status: 'NAO_RECOMENDADO',
          assignedConsultantId: null,
        });
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue({
          id: 'assess-1',
          consultantId: 'consultant-1',
          startTime: new Date('2026-09-10T08:00:00.000Z'),
        });

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([refused]);
        expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
      });

      it('participante que não existe: recusa, sem o código', async () => {
        mockPrisma.trainingParticipant.findUnique.mockResolvedValue(null);
        mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);

        const result = await service.syncFromMobile([dto], 'consultant-1');

        expect(result).toEqual([
          { trainingParticipantId: 'tp-1', status: 'rejected', error: 'Participante não encontrado' },
        ]);
        expect(mockPrisma.practicalAssessment.create).not.toHaveBeenCalled();
      });
    });

    it('confere quem está com o participante pela linha dele', async () => {
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
      mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

      await service.syncFromMobile([dto], 'consultant-1');

      expect(mockPrisma.trainingParticipant.findUnique).toHaveBeenCalledWith({
        where: { id: 'tp-1' },
        select: { status: true, assignedConsultantId: true },
      });
    });

    it('num lote, recusa só a avaliação de quem não está com o participante', async () => {
      const outro = { ...dto, trainingParticipantId: 'tp-2' };
      mockPrisma.trainingParticipant.findUnique.mockImplementation(
        ({ where }: { where: { id: string } }) =>
          Promise.resolve(
            where.id === 'tp-1'
              ? { status: 'EM_AVALIACAO', assignedConsultantId: 'consultant-1' }
              : { status: 'PENDENTE', assignedConsultantId: null },
          ),
      );
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue(null);
      mockPrisma.practicalAssessment.create.mockResolvedValue({ id: 'assess-1', items: [] });

      const result = await service.syncFromMobile([dto, outro], 'consultant-1');

      expect(result).toEqual([
        { trainingParticipantId: 'tp-1', status: 'fulfilled', assessmentId: 'assess-1' },
        expect.objectContaining({
          trainingParticipantId: 'tp-2',
          status: 'rejected',
          code: 'NOT_ASSIGNED',
        }),
      ]);
      expect(mockPrisma.practicalAssessment.create).toHaveBeenCalledTimes(1);
    });
  });
});

describe('PracticalAssessmentsService.findOne (Fase 8D-1)', () => {
  it('uma avaliação que não existe é 404, e não 500', async () => {
    const prisma = { practicalAssessment: { findUnique: jest.fn().mockResolvedValue(null) } };
    const service = new PracticalAssessmentsService(prisma as unknown as PrismaService, {} as StorageService);

    await expect(service.findOne('nao-existe')).rejects.toThrow(NotFoundException);
  });
});

describe('PracticalAssessmentsService.findByParticipant', () => {
  it('inclui o nome de quem avaliou, sem tirar os itens', async () => {
    const findUnique = jest.fn().mockResolvedValue(null);
    const service = new PracticalAssessmentsService(
      { practicalAssessment: { findUnique } } as unknown as PrismaService,
      {} as StorageService,
    );

    await service.findByParticipant('tp-1');

    const args = findUnique.mock.calls[0][0];
    expect(args.where).toEqual({ trainingParticipantId: 'tp-1' });
    expect(args.include.consultant).toEqual({ select: { id: true, name: true } });
    expect(args.include.items).toEqual({
      include: { infractionNote: { include: { infraction: { include: { category: true } } } } },
    });
  });
});

describe('PracticalAssessmentsController: quem lê uma avaliação (Fase 8D-1)', () => {
  // As duas leituras devolvem notas e infrações: só ADMIN e CONSULTANT. O
  // `JwtAuthGuard` está na classe; o `RolesGuard`, que lê o papel, nos métodos.
  const reflector = new Reflector();

  it.each([
    ['findByParticipant', PracticalAssessmentsController.prototype.findByParticipant],
    ['findOne', PracticalAssessmentsController.prototype.findOne],
  ])('%s exige ADMIN ou CONSULTANT, pelo RolesGuard', (_name, handler) => {
    expect(reflector.get<UserRole[]>(ROLES_KEY, handler)).toEqual([
      UserRole.ADMIN,
      UserRole.CONSULTANT,
    ]);
    expect(reflector.get(GUARDS_METADATA, handler)).toEqual([RolesGuard]);
  });

  it('a classe continua exigindo o login', () => {
    expect(reflector.get(GUARDS_METADATA, PracticalAssessmentsController)).toEqual([JwtAuthGuard]);
  });
});

describe('PracticalAssessmentsService.updateTimes (correção de data e horários)', () => {
  function build(existing: unknown = { id: 'pa-1' }) {
    const prisma = {
      practicalAssessment: {
        findUnique: jest.fn().mockResolvedValue(existing),
        update: jest.fn().mockImplementation(({ data }) => Promise.resolve({ id: 'pa-1', ...data })),
      },
    };
    const service = new PracticalAssessmentsService(prisma as unknown as PrismaService, {} as StorageService);
    return { prisma, service };
  }

  it('grava a data à meia-noite UTC e os dois horários, sem mexer em nota nem itens', async () => {
    const { prisma, service } = build();

    await service.updateTimes('pa-1', {
      date: '2026-11-20',
      startTime: '2026-11-20T11:30:00.000Z',
      endTime: '2026-11-20T12:10:00.000Z',
    });

    expect(prisma.practicalAssessment.update).toHaveBeenCalledWith({
      where: { id: 'pa-1' },
      data: {
        date: new Date('2026-11-20T00:00:00.000Z'),
        startTime: new Date('2026-11-20T11:30:00.000Z'),
        endTime: new Date('2026-11-20T12:10:00.000Z'),
        revision: { increment: 1 },
      },
      select: { id: true, date: true, startTime: true, endTime: true },
    });
  });

  it('sobe a revision: uma edição feita sobre o horário antigo não desfaz a correção (02/12/2026)', async () => {
    const { prisma, service } = build();

    await service.updateTimes('pa-1', {
      date: '2026-11-20',
      startTime: '2026-11-20T11:30:00.000Z',
    });

    expect(prisma.practicalAssessment.update.mock.calls[0][0].data.revision).toEqual({ increment: 1 });
  });

  it('sem hora de término, limpa o término', async () => {
    const { prisma, service } = build();
    await service.updateTimes('pa-1', { date: '2026-11-20', startTime: '2026-11-20T11:30:00.000Z' });
    expect(prisma.practicalAssessment.update.mock.calls[0][0].data.endTime).toBeNull();
  });

  it('término antes ou igual ao início é 400', async () => {
    const { prisma, service } = build();
    await expect(
      service.updateTimes('pa-1', {
        date: '2026-11-20',
        startTime: '2026-11-20T11:30:00.000Z',
        endTime: '2026-11-20T11:30:00.000Z',
      }),
    ).rejects.toThrow(BadRequestException);
    expect(prisma.practicalAssessment.update).not.toHaveBeenCalled();
  });

  it('dia que não existe (31/02) é 400, e não vira 3 de março', async () => {
    const { service } = build();
    await expect(
      service.updateTimes('pa-1', { date: '2026-02-31', startTime: '2026-03-03T11:30:00.000Z' }),
    ).rejects.toThrow(BadRequestException);
  });

  it('avaliação que não existe é 404', async () => {
    const { prisma, service } = build(null);
    await expect(
      service.updateTimes('nao-existe', { date: '2026-11-20', startTime: '2026-11-20T11:30:00.000Z' }),
    ).rejects.toThrow(NotFoundException);
    expect(prisma.practicalAssessment.update).not.toHaveBeenCalled();
  });
});

describe('UpdateAssessmentTimesDto', () => {
  const check = (body: object) => validate(plainToInstance(UpdateAssessmentTimesDto, body));

  it('aceita data AAAA-MM-DD e horários ISO', async () => {
    expect(
      await check({ date: '2026-11-20', startTime: '2026-11-20T11:30:00.000Z', endTime: '2026-11-20T12:00:00.000Z' }),
    ).toHaveLength(0);
  });

  it.each([
    [{ date: '20/11/2026', startTime: '2026-11-20T11:30:00.000Z' }, 'date'],
    [{ date: '2026-11-20', startTime: '08:30' }, 'startTime'],
    [{ date: '2026-11-20', startTime: '2026-11-20T11:30:00.000Z', endTime: 'amanhã' }, 'endTime'],
    [{ startTime: '2026-11-20T11:30:00.000Z' }, 'date'],
  ])('recusa %p (campo %s)', async (body, field) => {
    const errors = await check(body);
    expect(errors.map((e) => e.property)).toContain(field);
  });
});

describe('PracticalAssessmentsController.updateTimes', () => {
  const reflector = new Reflector();

  it('só o ADMIN corrige data e horários, pelo RolesGuard', () => {
    const handler = PracticalAssessmentsController.prototype.updateTimes;
    expect(reflector.get<UserRole[]>(ROLES_KEY, handler)).toEqual([UserRole.ADMIN]);
    expect(reflector.get(GUARDS_METADATA, handler)).toEqual([RolesGuard]);
  });
});

describe('AssignOfflineDto', () => {
  // As opções do `ValidationPipe` do `main.ts`.
  const check = (body: object) =>
    validate(plainToInstance(AssignOfflineDto, body), {
      whitelist: true,
      forbidNonWhitelisted: true,
    });

  it.each([
    [{ participantId: 'tp-1' }],
    [{ participantId: 'tp-1', knownAssessmentStartTime: null }],
    [{ participantId: 'tp-1', knownAssessmentStartTime: '2026-11-20T13:05:00.000Z' }],
  ])('aceita %p', async (item) => {
    expect(await check({ claims: [item] })).toHaveLength(0);
  });

  it.each<[string, object[]]>([
    ['lista vazia', []],
    ['mais de 200 itens', Array.from({ length: 201 }, (_, i) => ({ participantId: `tp-${i}` }))],
    ['sem participantId', [{}]],
    ['participantId que não é texto', [{ participantId: 1 }]],
    ['data que não é ISO', [{ participantId: 'tp-1', knownAssessmentStartTime: 'ontem' }]],
    ['campo desconhecido no item', [{ participantId: 'tp-1', consultantId: 'outro' }]],
  ])('recusa %s', async (_name, claims) => {
    const errors = await check({ claims });
    expect(errors.map((e) => e.property)).toEqual(['claims']);
  });
});

describe('PracticalAssessmentsController.assignOffline', () => {
  it('exige ADMIN ou CONSULTANT, pelo RolesGuard', () => {
    const reflector = new Reflector();
    const handler = PracticalAssessmentsController.prototype.assignOffline;
    expect(reflector.get<UserRole[]>(ROLES_KEY, handler)).toEqual([
      UserRole.ADMIN,
      UserRole.CONSULTANT,
    ]);
    expect(reflector.get(GUARDS_METADATA, handler)).toEqual([RolesGuard]);
  });

  it('o consultor vem do token', () => {
    const service = { assignOffline: jest.fn().mockReturnValue('ok') };
    const controller = new PracticalAssessmentsController(
      service as unknown as PracticalAssessmentsService,
    );
    const dto = { claims: [{ participantId: 'tp-1' }] };
    const user = { sub: 'user-1', role: 'CONSULTANT', consultantId: 'c-1' } as JwtPayload;

    expect(controller.assignOffline(dto, user)).toBe('ok');
    expect(service.assignOffline).toHaveBeenCalledWith(dto, 'c-1', 'user-1');
  });
});

describe('PracticalAssessmentsController.unassign', () => {
  it('passa o papel de quem pediu: é ele que deixa o ADMIN liberar participante de outro consultor', () => {
    const service = { unassignParticipants: jest.fn().mockReturnValue('ok') };
    const controller = new PracticalAssessmentsController(
      service as unknown as PracticalAssessmentsService,
    );
    const dto = { participantIds: ['tp-1'] };
    const admin = { sub: 'user-admin', email: 'admin@sim.com', role: 'ADMIN' } as JwtPayload;

    expect(controller.unassign(dto, admin)).toBe('ok');
    expect(service.unassignParticipants).toHaveBeenCalledWith(dto, undefined, 'user-admin', 'ADMIN');
  });
});

describe('PracticalAssessmentsService.editAssessment (edição de avaliação concluída, 01/12/2026)', () => {
  const CERT_URL = 'https://x.supabase.co/storage/v1/object/public/certificates/tp-1/c1.pdf';
  const REPORT_URL = 'https://x.supabase.co/storage/v1/object/public/reports/tp-1/r1.pdf';
  const START = '2026-12-02T11:00:00.000Z';
  const END = '2026-12-02T11:30:00.000Z';

  function baseAssessment(over: Record<string, unknown> = {}, participant: Record<string, unknown> = {}) {
    return {
      id: 'pa-1',
      consultantId: 'c-1',
      revision: 2,
      score: 80,
      reportPdfUrl: REPORT_URL,
      startTime: new Date(START),
      endTime: new Date(END),
      items: [{ infractionNoteId: 'n-old', observation: null }],
      trainingParticipant: {
        id: 'tp-1',
        status: 'APROVADO',
        certificate: { pdfUrl: CERT_URL },
        training: { status: 'EM_ANDAMENTO' },
        ...participant,
      },
      ...over,
    };
  }

  function build(assessment: unknown = baseAssessment()) {
    const tx = {
      practicalAssessment: {
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
        update: jest.fn().mockResolvedValue({}),
        findUniqueOrThrow: jest.fn().mockResolvedValue({ score: 0, revision: 3, startTime: new Date(START) }),
      },
      assessmentItem: {
        deleteMany: jest.fn().mockResolvedValue({ count: 1 }),
        createMany: jest.fn().mockResolvedValue({ count: 1 }),
        findMany: jest
          .fn()
          .mockResolvedValue([{ infractionNote: { deduction: 5, infraction: { category: { id: 'cv' } } } }]),
      },
      assessmentCategory: { findMany: jest.fn().mockResolvedValue([{ id: 'cv', _count: { infractions: 2 } }]) },
      trainingParticipant: {
        update: jest.fn().mockResolvedValue({}),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
        findUnique: jest.fn().mockResolvedValue({ status: 'APROVADO', training: { status: 'EM_ANDAMENTO' } }),
        findUniqueOrThrow: jest.fn().mockResolvedValue({ training: { courseId: 'course-1' } }),
      },
      certificate: { deleteMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    const prisma = {
      practicalAssessment: { findUnique: jest.fn().mockResolvedValue(assessment) },
      infractionNote: {
        findMany: jest
          .fn()
          .mockImplementation(({ where }: { where: { id: { in: string[] } } }) =>
            Promise.resolve(where.id.in.map((id) => ({ id }))),
          ),
      },
      user: { findUnique: jest.fn().mockResolvedValue({ consultantId: 'c-1' }) },
      $transaction: jest.fn().mockImplementation((fn: (t: unknown) => unknown) => fn(tx)),
    };
    const storage = { delete: jest.fn().mockResolvedValue(undefined) };
    const service = new PracticalAssessmentsService(
      prisma as unknown as PrismaService,
      storage as unknown as StorageService,
    );
    return { prisma, tx, storage, service };
  }

  const dto = { knownRevision: 2, items: [{ infractionNoteId: 'n-m', observation: '  Parou  ' }] };
  const asOwner = (service: PracticalAssessmentsService, body: EditAssessmentDto = dto, id = 'pa-1') =>
    service.editAssessment(id, body, 'c-1', 'u-1', UserRole.CONSULTANT);

  async function refusal(promise: Promise<unknown>): Promise<HttpException> {
    try {
      await promise;
    } catch (e) {
      return e as HttpException;
    }
    throw new Error('a edição não foi recusada');
  }

  it('o dono edita: troca as faltas, sobe a revision, recalcula a nota e devolve o resultado', async () => {
    const { tx, service } = build();

    const result = await asOwner(service);

    expect(tx.practicalAssessment.updateMany).toHaveBeenCalledWith({
      where: { id: 'pa-1', revision: 2 },
      data: { revision: { increment: 1 } },
    });
    expect(tx.assessmentItem.deleteMany).toHaveBeenCalledWith({ where: { assessmentId: 'pa-1' } });
    expect(tx.assessmentItem.createMany).toHaveBeenCalledWith({
      data: [{ assessmentId: 'pa-1', infractionNoteId: 'n-m', observation: 'Parou' }],
    });
    expect(result).toEqual({
      assessmentId: 'pa-1',
      revision: 3,
      score: 0,
      participantStatus: 'NAO_RECOMENDADO',
      startTime: START,
    });
  });

  it('a nota virada para baixo muda o participante para Não recomendado, sem consultor', async () => {
    const { tx, service } = build();
    await asOwner(service);
    expect(tx.trainingParticipant.update).toHaveBeenCalledWith({
      where: { id: 'tp-1' },
      data: { status: 'NAO_RECOMENDADO', assignedConsultantId: null },
    });
  });

  it('a nota virada para cima muda Não recomendado para Aprovado', async () => {
    const { tx, service } = build(baseAssessment({ score: 0 }, { status: 'NAO_RECOMENDADO' }));
    tx.assessmentItem.findMany.mockResolvedValue([]);
    tx.practicalAssessment.findUniqueOrThrow.mockResolvedValue({ score: 100, revision: 3, startTime: new Date(START) });

    const result = await asOwner(service, { knownRevision: 2, items: [] });

    expect(tx.trainingParticipant.update).toHaveBeenCalledWith({
      where: { id: 'tp-1' },
      data: { status: 'APROVADO', assignedConsultantId: null },
    });
    expect(result.participantStatus).toBe('APROVADO');
  });

  it('ADMIN edita a avaliação de outro consultor, mesmo sem perfil de consultor', async () => {
    const { service, prisma } = build();
    prisma.user.findUnique.mockResolvedValue({ consultantId: null });
    await expect(service.editAssessment('pa-1', dto, undefined, 'admin-1', UserRole.ADMIN)).resolves.toMatchObject({
      revision: 3,
    });
  });

  it('consultor que não avaliou: NOT_OWNER (409, com o código no corpo)', async () => {
    const { service } = build(baseAssessment({ consultantId: 'c-outro' }));
    const error = await refusal(asOwner(service));
    expect(error.getStatus()).toBe(409);
    expect(error.getResponse()).toMatchObject({ code: 'NOT_OWNER' });
  });

  it('usuário sem perfil de consultor também é NOT_OWNER', async () => {
    const { service, prisma } = build();
    prisma.user.findUnique.mockResolvedValue({ consultantId: null });
    const error = await refusal(service.editAssessment('pa-1', dto, undefined, 'u-9', UserRole.CONSULTANT));
    expect(error.getResponse()).toMatchObject({ code: 'NOT_OWNER' });
  });

  it.each(['CONCLUIDO', 'CANCELADO', 'PLANEJADO'])('sessão %s: SESSION_CLOSED', async (status) => {
    const { service, tx } = build(baseAssessment({}, { training: { status } }));
    const error = await refusal(asOwner(service));
    expect(error.getStatus()).toBe(409);
    expect(error.getResponse()).toMatchObject({ code: 'SESSION_CLOSED' });
    expect(tx.assessmentItem.deleteMany).not.toHaveBeenCalled();
  });

  it('participante EM_AVALIACAO (alguém reservou para reavaliar): IN_REASSESSMENT', async () => {
    const { service } = build(baseAssessment({}, { status: 'EM_AVALIACAO' }));
    const error = await refusal(asOwner(service));
    expect(error.getResponse()).toMatchObject({ code: 'IN_REASSESSMENT' });
  });

  it('knownRevision diferente da atual: REVISION_CONFLICT', async () => {
    const { service } = build(baseAssessment({ revision: 5 }));
    const error = await refusal(asOwner(service));
    expect(error.getResponse()).toMatchObject({ code: 'REVISION_CONFLICT' });
  });

  it('reenvio de uma edição já aplicada (revision = known + 1, mesmas faltas): sucesso sem gravar', async () => {
    const applied = baseAssessment(
      { revision: 3, score: 0, items: [{ infractionNoteId: 'n-m', observation: 'Parou' }] },
      { status: 'NAO_RECOMENDADO', certificate: null },
    );
    const { service, tx, storage } = build(applied);

    const result = await asOwner(service);

    expect(result).toEqual({
      assessmentId: 'pa-1',
      revision: 3,
      score: 0,
      participantStatus: 'NAO_RECOMENDADO',
      startTime: START,
    });
    expect(tx.practicalAssessment.updateMany).not.toHaveBeenCalled();
    expect(storage.delete).not.toHaveBeenCalled();
  });

  describe('horário (02/12/2026)', () => {
    const NEW_START = '2026-12-02T10:40:00.000Z';
    const NEW_END = '2026-12-02T11:05:00.000Z';
    const timesWritten = (tx: ReturnType<typeof build>['tx']) =>
      tx.practicalAssessment.update.mock.calls.map(([arg]: [{ data: Record<string, unknown> }]) => arg.data);

    it('grava início e fim na mesma transação e devolve o startTime gravado', async () => {
      const { tx, service } = build();
      tx.practicalAssessment.findUniqueOrThrow.mockResolvedValue({
        score: 0,
        revision: 3,
        startTime: new Date(NEW_START),
      });

      const result = await asOwner(service, { ...dto, startTime: NEW_START, endTime: NEW_END });

      expect(timesWritten(tx)).toContainEqual(
        expect.objectContaining({ startTime: new Date(NEW_START), endTime: new Date(NEW_END) }),
      );
      expect(result.startTime).toBe(NEW_START);
    });

    it('sem horário no corpo (app antigo): não mexe no horário gravado', async () => {
      const { tx, service } = build();

      await asOwner(service);

      for (const data of timesWritten(tx)) {
        expect(data).not.toHaveProperty('startTime');
        expect(data).not.toHaveProperty('endTime');
      }
    });

    it('fim antes do início: 400 e nada gravado', async () => {
      const { tx, service } = build();

      await expect(
        asOwner(service, { ...dto, startTime: NEW_END, endTime: NEW_START }),
      ).rejects.toThrow('A hora de término precisa ser depois da hora de início');
      expect(tx.practicalAssessment.updateMany).not.toHaveBeenCalled();
    });

    it('só o fim, antes do início gravado: 400', async () => {
      const { tx, service } = build();

      await expect(asOwner(service, { ...dto, endTime: '2026-12-02T10:00:00.000Z' })).rejects.toThrow(
        BadRequestException,
      );
      expect(tx.practicalAssessment.updateMany).not.toHaveBeenCalled();
    });

    it('só o horário mudou (mesmas faltas): grava, sobe a revision e apaga os documentos', async () => {
      const { tx, service } = build(baseAssessment({ items: [{ infractionNoteId: 'n-m', observation: 'Parou' }] }));

      await asOwner(service, { ...dto, startTime: NEW_START, endTime: NEW_END });

      expect(tx.practicalAssessment.updateMany).toHaveBeenCalledWith({
        where: { id: 'pa-1', revision: 2 },
        data: { revision: { increment: 1 } },
      });
      expect(tx.certificate.deleteMany).toHaveBeenCalled();
    });

    it('reenvio com o mesmo horário já gravado: sucesso sem gravar', async () => {
      const applied = baseAssessment(
        {
          revision: 3,
          score: 0,
          startTime: new Date(NEW_START),
          endTime: new Date(NEW_END),
          items: [{ infractionNoteId: 'n-m', observation: 'Parou' }],
        },
        { status: 'NAO_RECOMENDADO', certificate: null },
      );
      const { service, tx } = build(applied);

      const result = await asOwner(service, { ...dto, startTime: NEW_START, endTime: NEW_END });

      expect(result).toMatchObject({ revision: 3, startTime: NEW_START });
      expect(tx.practicalAssessment.updateMany).not.toHaveBeenCalled();
    });

    it('revision = known + 1, mesmas faltas, mas outro horário: REVISION_CONFLICT', async () => {
      const { service } = build(
        baseAssessment({ revision: 3, items: [{ infractionNoteId: 'n-m', observation: 'Parou' }] }),
      );

      const error = await refusal(asOwner(service, { ...dto, startTime: NEW_START, endTime: NEW_END }));

      expect(error.getResponse()).toMatchObject({ code: 'REVISION_CONFLICT' });
    });
  });

  it('o reenvio vale mesmo depois de a sessão ser concluída: a edição já tinha sido aceita', async () => {
    const applied = baseAssessment(
      { revision: 3, score: 0, items: [{ infractionNoteId: 'n-m', observation: 'Parou' }] },
      { status: 'NAO_RECOMENDADO', training: { status: 'CONCLUIDO' } },
    );
    const { service } = build(applied);
    await expect(asOwner(service)).resolves.toMatchObject({ revision: 3 });
  });

  it('revision = known + 1 mas com faltas diferentes é REVISION_CONFLICT', async () => {
    const { service } = build(
      baseAssessment({ revision: 3, items: [{ infractionNoteId: 'n-outra', observation: null }] }),
    );
    const error = await refusal(asOwner(service));
    expect(error.getResponse()).toMatchObject({ code: 'REVISION_CONFLICT' });
  });

  it('avaliação inexistente: 404 com code NOT_FOUND', async () => {
    const { service } = build(null);
    const error = await refusal(asOwner(service, dto, 'nao-existe'));
    expect(error.getStatus()).toBe(404);
    expect(error.getResponse()).toMatchObject({ code: 'NOT_FOUND' });
  });

  it('nota que não existe: 400, sem gravar nada', async () => {
    const { service, prisma, tx } = build();
    prisma.infractionNote.findMany.mockResolvedValue([]);
    await expect(asOwner(service)).rejects.toThrow(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
    expect(tx.assessmentItem.deleteMany).not.toHaveBeenCalled();
  });

  it('perder a corrida da gravação (updateMany sem linha) vira REVISION_CONFLICT', async () => {
    const { service, tx } = build();
    tx.practicalAssessment.updateMany.mockResolvedValue({ count: 0 });
    const error = await refusal(asOwner(service));
    expect(error.getResponse()).toMatchObject({ code: 'REVISION_CONFLICT' });
    expect(tx.assessmentItem.deleteMany).not.toHaveBeenCalled();
  });

  it('trava a linha do participante antes de gravar: reserva de reavaliação que chegou no meio vira IN_REASSESSMENT', async () => {
    const { service, tx } = build();
    tx.trainingParticipant.updateMany.mockResolvedValue({ count: 0 });
    tx.trainingParticipant.findUnique.mockResolvedValue({ status: 'EM_AVALIACAO', training: { status: 'EM_ANDAMENTO' } });

    const error = await refusal(asOwner(service));

    expect(error.getResponse()).toMatchObject({ code: 'IN_REASSESSMENT' });
    expect(tx.trainingParticipant.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({ id: 'tp-1', status: { not: 'EM_AVALIACAO' }, training: { status: 'EM_ANDAMENTO' } }),
      }),
    );
    expect(tx.practicalAssessment.updateMany).not.toHaveBeenCalled();
    expect(tx.assessmentItem.deleteMany).not.toHaveBeenCalled();
  });

  it('treinamento concluído no meio do caminho vira SESSION_CLOSED', async () => {
    const { service, tx } = build();
    tx.trainingParticipant.updateMany.mockResolvedValue({ count: 0 });
    tx.trainingParticipant.findUnique.mockResolvedValue({ status: 'APROVADO', training: { status: 'CONCLUIDO' } });

    const error = await refusal(asOwner(service));

    expect(error.getResponse()).toMatchObject({ code: 'SESSION_CLOSED' });
  });

  it('apaga o certificado e zera o relatório gerado, na mesma transação', async () => {
    const { service, tx } = build();
    await asOwner(service);
    expect(tx.certificate.deleteMany).toHaveBeenCalledWith({ where: { trainingParticipantId: 'tp-1' } });
    expect(tx.practicalAssessment.update).toHaveBeenCalledWith({
      where: { id: 'pa-1' },
      data: { reportPdfUrl: null, reportGeneratedAt: null },
    });
  });

  it('apaga os arquivos do Storage depois da transação', async () => {
    const { service, storage, prisma } = build();
    await asOwner(service);
    expect(storage.delete).toHaveBeenCalledWith('certificates', 'tp-1/c1.pdf');
    expect(storage.delete).toHaveBeenCalledWith('reports', 'tp-1/r1.pdf');
    expect(Math.min(...storage.delete.mock.invocationCallOrder)).toBeGreaterThan(
      prisma.$transaction.mock.invocationCallOrder[0],
    );
  });

  it('falha ao apagar arquivo não derruba nem desfaz uma edição aceita', async () => {
    const { service, storage } = build();
    storage.delete.mockRejectedValue(new Error('storage fora do ar'));
    await expect(asOwner(service)).resolves.toMatchObject({ revision: 3 });
  });

  it('sem certificado nem relatório gerados, não chama o Storage', async () => {
    const { service, storage } = build(baseAssessment({ reportPdfUrl: null }, { certificate: null }));
    await asOwner(service);
    expect(storage.delete).not.toHaveBeenCalled();
  });

  it('a observação é normalizada e truncada como no sync', async () => {
    const { service, tx } = build();
    await asOwner(service, {
      knownRevision: 2,
      items: [
        { infractionNoteId: 'n-a', observation: 'x'.repeat(600) },
        { infractionNoteId: 'n-b', observation: '   ' },
      ],
    });
    const rows = tx.assessmentItem.createMany.mock.calls[0][0].data;
    expect(rows[0].observation).toHaveLength(ASSESSMENT_OBSERVATION_MAX_LENGTH);
    expect(rows[1].observation).toBeNull();
  });
});

describe('EditAssessmentDto', () => {
  const check = (body: object) =>
    validate(plainToInstance(EditAssessmentDto, body), { whitelist: true, forbidNonWhitelisted: true });

  it('aceita a revisão e as faltas', async () => {
    expect(
      await check({ knownRevision: 0, items: [{ infractionNoteId: 'n1' }, { infractionNoteId: 'n2', observation: null }] }),
    ).toHaveLength(0);
  });

  it('aceita editar para nenhuma falta', async () => {
    expect(await check({ knownRevision: 1, items: [] })).toHaveLength(0);
  });

  it('aceita início e fim em ISO 8601', async () => {
    expect(
      await check({
        knownRevision: 1,
        items: [],
        startTime: '2026-12-02T11:00:00.000Z',
        endTime: '2026-12-02T11:30:00.000Z',
      }),
    ).toHaveLength(0);
  });

  it.each([
    [{ knownRevision: 1, items: [], startTime: '11:00' }],
    [{ knownRevision: 1, items: [], endTime: 'amanhã' }],
    [{ knownRevision: -1, items: [] }],
    [{ knownRevision: 1.5, items: [] }],
    [{ items: [] }],
    [{ knownRevision: 1 }],
    [{ knownRevision: 1, items: [{ observation: 'sem nota' }] }],
    [{ knownRevision: 1, items: [{ infractionNoteId: '' }] }],
  ])('recusa %p', async (body) => {
    expect((await check(body)).length).toBeGreaterThan(0);
  });
});

describe('PracticalAssessmentsController.edit', () => {
  const reflector = new Reflector();

  it('exige ADMIN ou CONSULTANT, pelo RolesGuard', () => {
    const handler = PracticalAssessmentsController.prototype.edit;
    expect(reflector.get<UserRole[]>(ROLES_KEY, handler)).toEqual([UserRole.ADMIN, UserRole.CONSULTANT]);
    expect(reflector.get(GUARDS_METADATA, handler)).toEqual([RolesGuard]);
  });

  it('o consultor, o usuário e o papel vêm do token', async () => {
    const service = { editAssessment: jest.fn().mockResolvedValue({}) };
    const controller = new PracticalAssessmentsController(service as unknown as PracticalAssessmentsService);
    const body = { knownRevision: 1, items: [] };

    await controller.edit('pa-1', body, {
      sub: 'u-1',
      consultantId: 'c-1',
      role: UserRole.CONSULTANT,
    } as JwtPayload);

    expect(service.editAssessment).toHaveBeenCalledWith('pa-1', body, 'c-1', 'u-1', UserRole.CONSULTANT);
  });
});
