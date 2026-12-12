import { BadRequestException, ForbiddenException, NotFoundException } from '@nestjs/common';
import { GUARDS_METADATA } from '@nestjs/common/constants';
import { Reflector } from '@nestjs/core';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { UserRole } from '@simtc/shared-types';
import { ReportsService } from 'src/reports/reports.service';
import { ReportsController } from 'src/reports/reports.controller';
import { ReportsModule } from 'src/reports/reports.module';
import { GenerateAttendanceListDto } from 'src/reports/dto/generate-attendance-list.dto';
import { SearchParticipantsQueryDto } from 'src/reports/dto/search-participants-query.dto';
import { CertificatesModule } from 'src/certificates/certificates.module';
import { PdfGeneratorService } from 'src/certificates/pdf-generator.service';
import { PrismaService } from 'src/prisma/prisma.service';
import { StorageService } from 'src/storage/storage.service';
import { ROLES_KEY } from 'src/auth/decorators/roles.decorator';
import { JwtAuthGuard } from 'src/auth/guards/jwt-auth.guard';
import { RolesGuard } from 'src/auth/guards/roles.guard';
import { JwtPayload } from '@simtc/shared-types';

describe('ReportsService.getSessionReport: assinatura do participante', () => {
  const prisma = { trainingSession: { findUniqueOrThrow: jest.fn() } };
  const service = new ReportsService(
    prisma as unknown as PrismaService,
    {} as PdfGeneratorService,
    {} as StorageService,
  );
  const admin = { sub: 'u1', role: 'ADMIN' } as unknown as JwtPayload;

  it('não expõe signaturePath/signatureUpdatedAt e devolve hasSignature', async () => {
    prisma.trainingSession.findUniqueOrThrow.mockResolvedValue({
      id: 's1',
      companyId: 'co1',
      consultants: [],
      participants: [
        {
          id: 'tp1',
          assessment: { id: 'a1', items: [] },
          certificate: null,
          participant: { id: 'p1', name: 'Maria', signaturePath: 'participants/p1/1.png', signatureUpdatedAt: new Date() },
        },
        {
          id: 'tp2',
          assessment: null,
          certificate: null,
          participant: { id: 'p2', name: 'Joao', signaturePath: null, signatureUpdatedAt: null },
        },
      ],
    });
    const result = await service.getSessionReport('s1', admin);
    const [a, b] = result.participants as any[];
    expect(a.participant.hasSignature).toBe(true);
    expect(b.participant.hasSignature).toBe(false);
    for (const p of [a.participant, b.participant]) {
      expect(p).not.toHaveProperty('signaturePath');
      expect(p).not.toHaveProperty('signatureUpdatedAt');
    }
    expect(a.assessment).toEqual({ id: 'a1', items: [] });
  });
});

describe('ReportsService.generateAttendanceList', () => {
  const OLD_URL = 'https://x/storage/v1/object/public/reports/s1/lista-presenca-1.pdf';
  const sessionRow = (overrides: Record<string, unknown> = {}) => ({
    id: 's1',
    status: 'EM_ANDAMENTO',
    date: new Date('2026-12-02T00:00:00Z'),
    city: 'Guaíba',
    state: 'RS',
    attendanceListUrl: null,
    company: { name: 'CMPC' },
    course: { name: 'Direção Defensiva', theoryHours: 8 },
    responsibleConsultant: { name: 'Carlos' },
    ...overrides,
  });
  const present = (id: string, name: string, signaturePath: string | null = null) => ({
    id,
    participant: { name, signaturePath },
  });

  let prisma: any;
  let pdf: { renderAttendanceList: jest.Mock };
  let storage: { upload: jest.Mock; delete: jest.Mock; getSignedUrl: jest.Mock };
  let service: ReportsService;

  beforeEach(() => {
    prisma = {
      trainingSession: {
        findUnique: jest.fn().mockResolvedValue(sessionRow()),
        update: jest.fn().mockResolvedValue({}),
      },
      trainingParticipant: { findMany: jest.fn() },
    };
    pdf = { renderAttendanceList: jest.fn().mockResolvedValue(Buffer.from('pdf')) };
    storage = {
      upload: jest.fn().mockResolvedValue('https://x/storage/v1/object/public/reports/s1/lista-presenca-2.pdf'),
      delete: jest.fn().mockResolvedValue(undefined),
      getSignedUrl: jest.fn().mockResolvedValue('https://signed/sig'),
    };
    service = new ReportsService(
      prisma as PrismaService,
      pdf as unknown as PdfGeneratorService,
      storage as unknown as StorageService,
    );
  });

  const dto = (ids: string[], items: string[] = []) => ({ items, trainingParticipantIds: ids }) as GenerateAttendanceListDto;

  it('gera so com os presentes, em ordem alfabetica pt-BR', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([
      present('t1', 'Zuleica'),
      present('t2', 'Ângela'),
      present('t3', 'Bruno'),
      present('t4', 'álvaro'),
    ]);

    await service.generateAttendanceList('s1', dto(['t1', 't2', 't3', 't4']));

    expect(prisma.trainingParticipant.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ where: { trainingSessionId: 's1', id: { in: ['t1', 't2', 't3', 't4'] } } }),
    );
    const data = pdf.renderAttendanceList.mock.calls[0][0];
    expect(data.rows.map((r: any) => r.name)).toEqual(['álvaro', 'Ângela', 'Bruno', 'Zuleica']);
    expect(data.rows.map((r: any) => r.number)).toEqual([1, 2, 3, 4]);
    expect(data).toMatchObject({
      companyName: 'CMPC',
      courseName: 'Direção Defensiva',
      date: '02/12/2026',
      location: 'Guaíba/RS',
      theoryHours: '8 horas',
      instructorName: 'Carlos',
    });
  });

  it('formata carga horária fracionada e instrutor removido', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(
      sessionRow({ course: { name: 'C', theoryHours: 1.5 }, responsibleConsultant: null }),
    );
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    await service.generateAttendanceList('s1', dto(['t1']));

    const data = pdf.renderAttendanceList.mock.calls[0][0];
    expect(data.theoryHours).toBe('1,5 horas');
    expect(data.instructorName).toBeNull();
  });

  it('uma hora de carga teorica fica no singular', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(sessionRow({ course: { name: 'C', theoryHours: 1 } }));
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    await service.generateAttendanceList('s1', dto(['t1']));

    expect(pdf.renderAttendanceList.mock.calls[0][0].theoryHours).toBe('1 hora');
  });

  it('sem assinatura a linha sai em branco e falha no storage tambem', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([
      present('t1', 'Ana'),
      present('t2', 'Bruno', 'participants/p2/1.png'),
      present('t3', 'Carla', 'participants/p3/1.png'),
    ]);
    storage.getSignedUrl.mockImplementation(async (_b: string, path: string) => {
      if (path === 'participants/p3/1.png') throw new Error('storage fora');
      return 'https://signed/p2';
    });

    await service.generateAttendanceList('s1', dto(['t1', 't2', 't3']));

    const rows = pdf.renderAttendanceList.mock.calls[0][0].rows;
    expect(rows.map((r: any) => r.signatureUrl)).toEqual([null, 'https://signed/p2', null]);
    expect(storage.getSignedUrl).toHaveBeenCalledTimes(2);
    expect(storage.getSignedUrl).toHaveBeenCalledWith('signatures', 'participants/p2/1.png', 300);
    expect(storage.upload).toHaveBeenCalled();
  });

  it('itens com trim, vazios descartados', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    await service.generateAttendanceList('s1', dto(['t1'], ['Freios', 'ABS']));

    expect(pdf.renderAttendanceList.mock.calls[0][0].items).toEqual(['Freios', 'ABS']);
  });

  it('400 para treinamento CANCELADO', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(sessionRow({ status: 'CANCELADO' }));

    await expect(service.generateAttendanceList('s1', dto(['t1']))).rejects.toThrow(BadRequestException);
    expect(pdf.renderAttendanceList).not.toHaveBeenCalled();
    expect(storage.upload).not.toHaveBeenCalled();
  });

  it('400 para treinamento sem data', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(sessionRow({ date: null }));

    await expect(service.generateAttendanceList('s1', dto(['t1']))).rejects.toThrow('Cadastre a data do treinamento');
    expect(pdf.renderAttendanceList).not.toHaveBeenCalled();
    expect(storage.upload).not.toHaveBeenCalled();
  });

  it('404 para treinamento inexistente', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(null);

    await expect(service.generateAttendanceList('s1', dto(['t1']))).rejects.toThrow(NotFoundException);
    expect(pdf.renderAttendanceList).not.toHaveBeenCalled();
    expect(storage.upload).not.toHaveBeenCalled();
  });

  it('400 quando algum id nao e deste treinamento', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana Secreta')]);

    const error = await service.generateAttendanceList('s1', dto(['t1', 'outro'])).catch((e) => e);

    expect(error).toBeInstanceOf(BadRequestException);
    expect(error.message).toBe('Algum participante não pertence a este treinamento. Atualize a página e tente de novo.');
    expect(error.message).not.toContain('Ana');
    expect(pdf.renderAttendanceList).not.toHaveBeenCalled();
    expect(storage.upload).not.toHaveBeenCalled();
  });

  it('ids repetidos contam uma vez', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    await service.generateAttendanceList('s1', dto(['t1', 't1', 't1']));

    expect(prisma.trainingParticipant.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ where: { trainingSessionId: 's1', id: { in: ['t1'] } } }),
    );
    expect(pdf.renderAttendanceList.mock.calls[0][0].rows).toHaveLength(1);
  });

  it('sobe em reports/{id}/lista-presenca-{timestamp}.pdf, grava e so depois apaga a anterior', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(sessionRow({ attendanceListUrl: OLD_URL }));
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    const result = await service.generateAttendanceList('s1', dto(['t1']));

    expect(storage.upload).toHaveBeenCalledWith(
      'reports',
      expect.stringMatching(/^s1\/lista-presenca-\d+\.pdf$/),
      Buffer.from('pdf'),
      'application/pdf',
    );
    expect(prisma.trainingSession.update).toHaveBeenCalledWith({
      where: { id: 's1' },
      data: {
        attendanceListUrl: 'https://x/storage/v1/object/public/reports/s1/lista-presenca-2.pdf',
        attendanceListGeneratedAt: expect.any(Date),
      },
    });
    expect(storage.delete).toHaveBeenCalledWith('reports', 's1/lista-presenca-1.pdf');
    expect(storage.delete.mock.invocationCallOrder[0]).toBeGreaterThan(
      prisma.trainingSession.update.mock.invocationCallOrder[0],
    );
    expect(result).toEqual({ attendanceListGeneratedAt: expect.any(Date) });
  });

  it('sem lista anterior nao apaga nada', async () => {
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);

    await service.generateAttendanceList('s1', dto(['t1']));

    expect(storage.delete).not.toHaveBeenCalled();
  });

  it('falha ao apagar a anterior nao derruba a geracao', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(sessionRow({ attendanceListUrl: OLD_URL }));
    prisma.trainingParticipant.findMany.mockResolvedValue([present('t1', 'Ana')]);
    storage.delete.mockRejectedValue(new Error('storage fora'));

    await expect(service.generateAttendanceList('s1', dto(['t1']))).resolves.toEqual({
      attendanceListGeneratedAt: expect.any(Date),
    });
  });
});

describe('GenerateAttendanceListDto', () => {
  const run = (body: Record<string, unknown>) =>
    validate(plainToInstance(GenerateAttendanceListDto, { trainingParticipantIds: ['t1'], items: [], ...body }));

  it('aceita um corpo válido', async () => {
    expect(await run({ items: ['Freios'] })).toHaveLength(0);
  });

  it('recusa mais de 40 itens', async () => {
    expect(await run({ items: Array.from({ length: 41 }, (_, i) => `item ${i}`) })).not.toHaveLength(0);
  });

  it('recusa item de 301 caracteres e aceita de 300', async () => {
    const [error] = await run({ items: ['a'.repeat(301)] });
    expect(Object.values(error.constraints ?? {})).toContain('Cada item abordado pode ter até 300 caracteres');
    expect(await run({ items: ['a'.repeat(300)] })).toHaveLength(0);
  });

  it('apara os itens e descarta os vazios', () => {
    const dto = plainToInstance(GenerateAttendanceListDto, {
      trainingParticipantIds: ['t1'],
      items: ['  a  ', '', '   '],
    });
    expect(dto.items).toEqual(['a']);
  });

  it('recusa lista de presentes vazia', async () => {
    expect(await run({ trainingParticipantIds: [] })).not.toHaveLength(0);
  });

  it('recusa item que nao e texto', async () => {
    expect(await run({ items: [123] })).not.toHaveLength(0);
  });
});

describe('ReportsService.getAttendanceListDownloadUrl', () => {
  const LIST_URL = 'https://x/storage/v1/object/public/reports/s1/lista-presenca-1.pdf';
  let prisma: any;
  let storage: { getSignedUrl: jest.Mock };
  let service: ReportsService;
  const admin = { sub: 'u1', role: 'ADMIN' } as unknown as JwtPayload;
  const client = (companyId: string) => ({ sub: 'u2', role: 'CLIENT', companyId }) as unknown as JwtPayload;
  const row = (overrides: Record<string, unknown> = {}) => ({
    companyId: 'co1',
    date: new Date('2026-12-02T00:00:00Z'),
    attendanceListUrl: LIST_URL,
    company: { name: 'CMPC' },
    ...overrides,
  });

  beforeEach(() => {
    prisma = { trainingSession: { findUnique: jest.fn().mockResolvedValue(row()) } };
    storage = { getSignedUrl: jest.fn().mockResolvedValue('https://signed/lista') };
    service = new ReportsService(
      prisma as PrismaService,
      {} as PdfGeneratorService,
      storage as unknown as StorageService,
    );
  });

  it('ADMIN recebe a URL assinada com o nome do arquivo', async () => {
    await expect(service.getAttendanceListDownloadUrl('s1', admin)).resolves.toEqual({ url: 'https://signed/lista' });
    expect(storage.getSignedUrl).toHaveBeenCalledWith(
      'reports',
      's1/lista-presenca-1.pdf',
      300,
      '2026-12-02-CMPC-lista-presenca.pdf',
    );
  });

  it('CLIENT da empresa recebe a URL', async () => {
    await expect(service.getAttendanceListDownloadUrl('s1', client('co1'))).resolves.toEqual({
      url: 'https://signed/lista',
    });
  });

  it('CLIENT de outra empresa leva 403, mesmo sem lista', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(row({ attendanceListUrl: null }));
    await expect(service.getAttendanceListDownloadUrl('s1', client('outra'))).rejects.toThrow(ForbiddenException);
    expect(storage.getSignedUrl).not.toHaveBeenCalled();
  });

  it('sem lista gerada: 404', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(row({ attendanceListUrl: null }));
    await expect(service.getAttendanceListDownloadUrl('s1', admin)).rejects.toThrow('Lista de presença ainda não gerada');
  });

  it('treinamento inexistente: 404', async () => {
    prisma.trainingSession.findUnique.mockResolvedValue(null);
    await expect(service.getAttendanceListDownloadUrl('s1', admin)).rejects.toThrow(NotFoundException);
  });
});

describe('lista de presença: módulos e permissões das rotas', () => {
  const reflector = new Reflector();

  it('CertificatesModule exporta o PdfGeneratorService e o ReportsModule não o declara de novo', () => {
    expect(Reflect.getMetadata('exports', CertificatesModule)).toContain(PdfGeneratorService);
    expect(Reflect.getMetadata('providers', ReportsModule)).not.toContain(PdfGeneratorService);
    expect(Reflect.getMetadata('imports', ReportsModule)).toContain(CertificatesModule);
  });

  it('gerar exige ADMIN; baixar aceita ADMIN e CLIENT; as duas passam pelo RolesGuard', () => {
    const generate = ReportsController.prototype.generateAttendanceList;
    const download = ReportsController.prototype.getAttendanceListDownloadUrl;
    expect(reflector.get<UserRole[]>(ROLES_KEY, generate)).toEqual([UserRole.ADMIN]);
    expect(reflector.get<UserRole[]>(ROLES_KEY, download)).toEqual([UserRole.ADMIN, UserRole.CLIENT]);
    expect(reflector.get(GUARDS_METADATA, generate)).toEqual([RolesGuard]);
    expect(reflector.get(GUARDS_METADATA, download)).toEqual([RolesGuard]);
    expect(reflector.get(GUARDS_METADATA, ReportsController)).toEqual([JwtAuthGuard]);
  });

  it('as rotas antigas continuam sem @Roles', () => {
    for (const name of ['getAll', 'getSession', 'getCompanyHistory'] as const) {
      expect(reflector.get(ROLES_KEY, ReportsController.prototype[name])).toBeUndefined();
    }
  });
});

describe('ReportsService.searchParticipants', () => {
  const trainingRow = (id: string, date: string | null) => ({
    id: `tp-${id}`,
    participationType: 'TEORICA_E_PRATICA',
    status: 'APROVADO',
    assessment: { score: 90 },
    certificate: { id: `c-${id}` },
    training: {
      id: `s-${id}`,
      date: date ? new Date(date) : null,
      city: 'Guaíba',
      state: 'RS',
      status: 'CONCLUIDO',
      company: { id: 'co1', name: 'CMPC' },
      course: { id: 'cu1', name: 'Direção Defensiva' },
    },
  });
  const person = (overrides: Record<string, unknown> = {}) => ({
    id: 'p1',
    name: 'Maria Silva',
    cpf: '12345678900',
    signaturePath: 'participants/p1/1.png',
    signatureUpdatedAt: new Date(),
    trainings: [],
    ...overrides,
  });

  let prisma: any;
  let service: ReportsService;

  beforeEach(() => {
    prisma = {
      participant: {
        findUnique: jest.fn().mockResolvedValue(null),
        findMany: jest.fn().mockResolvedValue([]),
      },
    };
    service = new ReportsService(
      prisma as PrismaService,
      {} as PdfGeneratorService,
      {} as StorageService,
    );
  });

  it('CPF com mascara vira so digitos e usa findUnique', async () => {
    prisma.participant.findUnique.mockResolvedValue(person());
    const result = await service.searchParticipants('123.456.789-00');
    expect(prisma.participant.findUnique).toHaveBeenCalledWith(
      expect.objectContaining({ where: { cpf: '12345678900' }, include: expect.any(Object) }),
    );
    expect(prisma.participant.findMany).not.toHaveBeenCalled();
    expect(result).toHaveLength(1);
  });

  it('CPF sem cadastro devolve lista vazia', async () => {
    await expect(service.searchParticipants('12345678900')).resolves.toEqual([]);
  });

  it('nome: trim, contains insensitive, take 20', async () => {
    await service.searchParticipants('  silva ');
    expect(prisma.participant.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { name: { contains: 'silva', mode: 'insensitive' } },
        orderBy: { name: 'asc' },
        take: 20,
      }),
    );
    expect(prisma.participant.findUnique).not.toHaveBeenCalled();
  });

  it('nome com menos de 3 caracteres da 400', async () => {
    for (const q of ['ab', '  a ']) {
      await expect(service.searchParticipants(q)).rejects.toThrow(BadRequestException);
      await expect(service.searchParticipants(q)).rejects.toThrow(
        'Digite pelo menos 3 letras do nome ou o CPF completo',
      );
    }
    expect(prisma.participant.findUnique).not.toHaveBeenCalled();
    expect(prisma.participant.findMany).not.toHaveBeenCalled();
  });

  it('nao expoe signaturePath e devolve hasSignature', async () => {
    prisma.participant.findMany.mockResolvedValue([
      person(),
      person({ id: 'p2', signaturePath: null, signatureUpdatedAt: null }),
    ]);
    const [a, b] = (await service.searchParticipants('maria')) as any[];
    expect(a.hasSignature).toBe(true);
    expect(b.hasSignature).toBe(false);
    for (const p of [a, b]) {
      expect(p).not.toHaveProperty('signaturePath');
      expect(p).not.toHaveProperty('signatureUpdatedAt');
    }
  });

  it('treinamentos do mais recente ao mais antigo, sem data por ultimo', async () => {
    prisma.participant.findMany.mockResolvedValue([
      person({
        trainings: [
          trainingRow('velho', '2026-01-10T00:00:00Z'),
          trainingRow('semdata', null),
          trainingRow('novo', '2026-11-05T00:00:00Z'),
        ],
      }),
    ]);
    const [result] = (await service.searchParticipants('maria')) as any[];
    expect(result.trainings.map((t: any) => t.id)).toEqual(['tp-novo', 'tp-velho', 'tp-semdata']);
  });
});

describe('busca de treinando: permissões da rota', () => {
  const reflector = new Reflector();

  it('so ADMIN, pelo RolesGuard no método', () => {
    const search = ReportsController.prototype.searchParticipants;
    expect(reflector.get<UserRole[]>(ROLES_KEY, search)).toEqual([UserRole.ADMIN]);
    expect(reflector.get(GUARDS_METADATA, search)).toEqual([RolesGuard]);
  });

  it('q ausente da 400 e q com ate 100 caracteres passa', async () => {
    const missing = plainToInstance(SearchParticipantsQueryDto, {});
    expect((await validate(missing)).length).toBeGreaterThan(0);
    const tooLong = plainToInstance(SearchParticipantsQueryDto, { q: 'a'.repeat(101) });
    expect((await validate(tooLong)).length).toBeGreaterThan(0);
    const ok = plainToInstance(SearchParticipantsQueryDto, { q: 'maria' });
    expect(await validate(ok)).toHaveLength(0);
  });
});
