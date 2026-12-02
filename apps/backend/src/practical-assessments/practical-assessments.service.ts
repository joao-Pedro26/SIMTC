import {
  Injectable,
  BadRequestException,
  ConflictException,
  HttpStatus,
  Logger,
  NotFoundException,
} from '@nestjs/common';
import { Prisma, TrainingStatus } from '@prisma/client';
import { PrismaService } from '../prisma/prisma.service';
import { ASSESSMENT_OBSERVATION_MAX_LENGTH, SyncPracticalAssessmentDto, UserRole } from '@simtc/shared-types';
import { StorageService } from '../storage/storage.service';
import { EditAssessmentDto } from './dto/edit-assessment.dto';
import { AssignOfflineDto, OfflineClaimDto } from './dto/assign-offline.dto';
import { AssignParticipantsDto } from './dto/assign-participants.dto';
import { UpdateAssessmentTimesDto } from './dto/update-assessment-times.dto';
import { calculateCategoryScore, calculateOverallScore, getApprovalStatus } from '@simtc/shared-types';
import { statusAfterRelease } from '../participants/participant-release.util';
import {
  ASSIGN_REFUSAL_ALREADY_ASSESSED,
  ASSIGN_REFUSAL_NOT_ASSESSABLE,
  ASSIGN_REFUSAL_NOT_FOUND,
  ASSIGN_REFUSAL_SESSION_CLOSED,
  ASSIGN_REFUSAL_TAKEN,
  AssessmentEditRefusedException,
  EDIT_REFUSAL_IN_REASSESSMENT,
  EDIT_REFUSAL_NOT_FOUND,
  EDIT_REFUSAL_NOT_OWNER,
  EDIT_REFUSAL_REVISION_CONFLICT,
  EDIT_REFUSAL_SESSION_CLOSED,
  SYNC_REFUSAL_NOT_ASSIGNED,
  SyncRefusedException,
} from './sync-refused.exception';
import { findCourseCategories } from '../assessment-categories/course-categories.util';

/**
 * Os itens de um lote do app são enviados em paralelo e cada transação segura
 * uma conexão do pool até terminar; o app espera a resposta por até 20 s.
 * Com o padrão do Prisma (2 s para abrir), uma fila grande teria itens
 * recusados só por esperar conexão, e o app os trataria como recusa do servidor.
 */
const SYNC_TRANSACTION_OPTIONS = { maxWait: 10_000, timeout: 10_000 };

/**
 * Observacao livre do instrutor sobre uma falta. Nunca recusa: a avaliacao pode
 * ter sido feita offline e enviada horas depois, entao texto invalido ou longo
 * demais e saneado (nao-string/vazio -> null; acima do limite -> truncado).
 */
export function normalizeObservation(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const text = raw.replace(/\r\n/g, '\n').trim();
  if (text === '') return null;
  return text.slice(0, ASSESSMENT_OBSERVATION_MAX_LENGTH);
}

/**
 * Sessões que aceitam a reserva offline. `CONCLUIDO` entra pelo mesmo motivo do
 * `syncOne`: concluir no fim do dia não pode derrubar uma avaliação de campo.
 */
const OFFLINE_CLAIM_SESSION_STATUSES: TrainingStatus[] = ['EM_ANDAMENTO', 'CONCLUIDO'];

/** Resultado de uma reserva offline, no mesmo formato item a item do `sync`. */
export interface OfflineClaimResult {
  participantId: string;
  status: 'fulfilled' | 'rejected';
  error?: string;
  code?: string;
}

/** O que a edição de uma avaliação concluída devolve ao app. */
export interface EditAssessmentResult {
  assessmentId: string;
  revision: number;
  score: number;
  participantStatus: string;
  /** O início gravado (ISO): o app o guarda para a próxima reserva offline. */
  startTime: string;
}

/** As mesmas faltas, na mesma nota e com a mesma observação, em qualquer ordem. */
function sameFaults(
  current: Array<{ infractionNoteId: string; observation: string | null }>,
  wanted: Array<{ infractionNoteId: string; observation: string | null }>,
): boolean {
  const key = (f: { infractionNoteId: string; observation: string | null }) =>
    `${f.infractionNoteId}\u0000${f.observation ?? ''}`;
  const a = current.map(key).sort();
  const b = wanted.map(key).sort();
  return a.length === b.length && a.every((value, i) => value === b[i]);
}

/** O texto de cada recusa de uma reserva offline. */
const ASSIGN_REFUSAL_MESSAGES = {
  [ASSIGN_REFUSAL_TAKEN]:
    'Outro consultor ficou com este participante antes de a sua atribuição chegar.',
  [ASSIGN_REFUSAL_ALREADY_ASSESSED]:
    'Este participante foi avaliado por outro consultor enquanto você estava sem internet.',
  [ASSIGN_REFUSAL_SESSION_CLOSED]: 'Este treinamento não aceita mais avaliações.',
  [ASSIGN_REFUSAL_NOT_ASSESSABLE]: 'Este participante não tem avaliação prática.',
  [ASSIGN_REFUSAL_NOT_FOUND]: 'Participante não encontrado.',
} as const;

@Injectable()
export class PracticalAssessmentsService {
  private readonly logger = new Logger(PracticalAssessmentsService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly storage: StorageService,
  ) {}

  /**
   * Resolve o ID do Consultant a partir do consultantId do JWT ou,
   * como fallback, do userId (para admins com perfil de consultor vinculado).
   */
  async resolveConsultantId(consultantIdFromJwt?: string, userId?: string): Promise<string> {
    if (consultantIdFromJwt) return consultantIdFromJwt;
    if (!userId) throw new ConflictException('Consultor não identificado no token');

    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { consultantId: true },
    });
    if (!user?.consultantId) {
      throw new ConflictException(
        'Este usuário não possui um perfil de consultor associado. Associe um perfil de consultor para poder avaliar participantes.',
      );
    }
    return user.consultantId;
  }

  /** Recebe sync em lote do app mobile / web */
  async syncFromMobile(dtos: SyncPracticalAssessmentDto[], consultantIdFromJwt?: string, userId?: string) {
    const resolvedConsultantId = await this.resolveConsultantId(consultantIdFromJwt, userId);
    const results = await Promise.allSettled(
      dtos.map((dto) => this.syncOne(dto, resolvedConsultantId)),
    );
    return results.map((r, i) => ({
      trainingParticipantId: dtos[i].trainingParticipantId,
      status: r.status,
      // O app guarda os dois para poder corrigir a avaliação depois (edição de
      // avaliação concluída). Só o item aceito leva.
      ...(r.status === 'fulfilled'
        ? { assessmentId: r.value.id, revision: r.value.revision }
        : {}),
      error: r.status === 'rejected' ? (r.reason as Error).message : undefined,
      // Só a recusa que o app mobile trata à parte leva código.
      code:
        r.status === 'rejected' && r.reason instanceof SyncRefusedException
          ? r.reason.code
          : undefined,
    }));
  }

  private async syncOne(dto: SyncPracticalAssessmentDto, consultantIdFromJwt?: string) {
    // consultantId do JWT tem prioridade (web) — fallback pro campo do DTO (mobile)
    const consultantId = consultantIdFromJwt ?? dto.consultantId;
    if (!consultantId) {
      throw new ConflictException('Consultor não identificado para esta avaliação');
    }

    const existing = await this.prisma.practicalAssessment.findUnique({
      where: { trainingParticipantId: dto.trainingParticipantId },
    });

    // Só envia avaliação quem está com o participante (Fase 6B do app
    // mobile). Quem foi removido do treinamento, ou desatribuído pelo ADMIN,
    // com a avaliação em andamento não grava mais nada: o participante voltou
    // para a fila, e outro consultor pode já ter assumido — ou avaliado.
    const participant = await this.prisma.trainingParticipant.findUnique({
      where: { id: dto.trainingParticipantId },
      select: { status: true, assignedConsultantId: true },
    });
    if (!participant) {
      throw new ConflictException('Participante não encontrado');
    }
    // O status da sessão não conta (Fase 8D-1): o consultor avalia sem rede e
    // envia depois, e uma sessão concluída pelo ADMIN no fim do dia, antes do
    // envio, faria a avaliação de campo se perder. Basta o participante
    // continuar com quem envia.
    const isWithSender =
      participant.status === 'EM_AVALIACAO' && participant.assignedConsultantId === consultantId;
    if (!isWithSender) {
      // Reenvio: o primeiro envio desta mesma avaliação já foi aceito (por
      // isso o participante não está mais "em avaliação"), mas a resposta se
      // perdeu e o app tentou de novo. Não há o que regravar.
      const alreadySaved =
        existing != null &&
        existing.consultantId === consultantId &&
        existing.startTime.getTime() === new Date(dto.startTime).getTime();
      if (alreadySaved) return existing;

      throw new SyncRefusedException(
        SYNC_REFUSAL_NOT_ASSIGNED,
        'Este participante não está mais em avaliação com você. A avaliação não foi registrada.',
      );
    }

    // Tudo numa transação só (Fase 8D-1): uma falha no meio de uma
    // reavaliação deixava a avaliação aceita sem itens.
    return this.prisma.$transaction(async (tx) => {
      if (existing) {
        // Reavaliação: apaga os itens anteriores e atualiza o registro
        await tx.assessmentItem.deleteMany({
          where: { assessmentId: existing.id },
        });

        const updated = await tx.practicalAssessment.update({
          where: { id: existing.id },
          data: {
            consultantId,
            date: new Date(dto.date),
            startTime: new Date(dto.startTime),
            endTime: dto.endTime ? new Date(dto.endTime) : null,
            synced: true,
            revision: { increment: 1 },
            score: null, // resetar até calcular abaixo
            items: {
              create: dto.items.map((item) => ({
                infractionNoteId: item.infractionNoteId,
                observation: normalizeObservation(item.observation),
              })),
            },
          },
          include: {
            items: {
              include: {
                infractionNote: {
                  include: { infraction: { include: { category: true } } },
                },
              },
            },
          },
        });

        await this.applyScore(tx, updated.id, updated.items, dto.trainingParticipantId);
        return updated;
      }

      // Primeira avaliação
      const assessment = await tx.practicalAssessment.create({
        data: {
          trainingParticipantId: dto.trainingParticipantId,
          consultantId,
          date: new Date(dto.date),
          startTime: new Date(dto.startTime),
          endTime: dto.endTime ? new Date(dto.endTime) : undefined,
          synced: true,
          items: {
            create: dto.items.map((item) => ({
              infractionNoteId: item.infractionNoteId,
              observation: normalizeObservation(item.observation),
            })),
          },
        },
        include: {
          items: {
            include: {
              infractionNote: {
                include: { infraction: { include: { category: true } } },
              },
            },
          },
        },
      });

      await this.applyScore(tx, assessment.id, assessment.items, dto.trainingParticipantId);
      return assessment;
    }, SYNC_TRANSACTION_OPTIONS);
  }

  /** Calcula score e atualiza o assessment + status do participante, na
   * transação do envio. */
  private async applyScore(
    tx: Prisma.TransactionClient,
    assessmentId: string,
    items: Array<{
      infractionNote: {
        deduction: number;
        infraction: { category: { id: string } };
      };
    }>,
    trainingParticipantId: string,
  ) {
    const byCategory = new Map<string, number[]>();
    for (const item of items) {
      const categoryId = item.infractionNote.infraction.category.id;
      if (!byCategory.has(categoryId)) byCategory.set(categoryId, []);
      byCategory.get(categoryId)!.push(item.infractionNote.deduction);
    }

    // Só os tópicos do curso do treinamento entram na nota — inclusive os não
    // avaliados nesta sessão, que contam 100%. Itens marcados em tópicos fora
    // do curso (catálogo antigo no aparelho) não pesam.
    const { training } = await tx.trainingParticipant.findUniqueOrThrow({
      where: { id: trainingParticipantId },
      select: { training: { select: { courseId: true } } },
    });
    const courseCategories = await findCourseCategories(tx, training.courseId);

    const categoryScores = courseCategories.map((cat) =>
      calculateCategoryScore(byCategory.get(cat.id) ?? [], cat._count.infractions),
    );
    const overallScore = calculateOverallScore(categoryScores);
    const status = getApprovalStatus(overallScore);

    await tx.practicalAssessment.update({
      where: { id: assessmentId },
      data: { score: overallScore },
    });
    await tx.trainingParticipant.update({
      where: { id: trainingParticipantId },
      data: { status, assignedConsultantId: null },
    });
  }

  /**
   * Corrige as faltas de uma avaliação já aceita (edição de avaliação
   * concluída, 01/12/2026), pelo consultor que avaliou ou pelo ADMIN. As
   * faltas enviadas substituem as atuais; a nota e o status do participante
   * são recalculados, e o relatório e o certificado já gerados são apagados —
   * o admin gera de novo na web.
   *
   * `knownRevision` é a versão que o aparelho viu: se a avaliação mudou desde
   * então (reavaliação), a edição é recusada e nada é sobrescrito. O reenvio de
   * uma edição já aceita (a resposta se perdeu) responde sucesso sem gravar, e
   * vale antes de qualquer outra regra: ela já tinha sido aplicada.
   *
   * Desde 02/12/2026 a correção pode levar `startTime`/`endTime` (mesma
   * transação, mesmo apagamento dos documentos); ausentes, o horário gravado
   * fica. O reenvio só é reconhecido com o mesmo horário.
   *
   * Recusas definitivas levam `code` no corpo (ver `sync-refused.exception.ts`);
   * erro inesperado propaga, e o app tenta de novo.
   */
  async editAssessment(
    id: string,
    dto: EditAssessmentDto,
    consultantIdFromJwt: string | undefined,
    userId: string,
    role: string,
  ): Promise<EditAssessmentResult> {
    const assessment = await this.prisma.practicalAssessment.findUnique({
      where: { id },
      include: {
        items: { select: { infractionNoteId: true, observation: true } },
        trainingParticipant: {
          select: {
            id: true,
            status: true,
            certificate: { select: { pdfUrl: true } },
            training: { select: { status: true } },
          },
        },
      },
    });
    if (!assessment) {
      throw new AssessmentEditRefusedException(
        HttpStatus.NOT_FOUND,
        EDIT_REFUSAL_NOT_FOUND,
        'Avaliação não encontrada.',
      );
    }

    if (role !== UserRole.ADMIN) {
      const consultantId = await this.resolveConsultantId(consultantIdFromJwt, userId).catch(() => null);
      if (consultantId == null || assessment.consultantId !== consultantId) {
        throw new AssessmentEditRefusedException(
          HttpStatus.CONFLICT,
          EDIT_REFUSAL_NOT_OWNER,
          'Só quem avaliou este participante pode corrigir a avaliação.',
        );
      }
    }

    const participant = assessment.trainingParticipant;
    const wanted = dto.items.map((item) => ({
      infractionNoteId: item.infractionNoteId,
      observation: normalizeObservation(item.observation),
    }));
    const startTime = dto.startTime !== undefined ? new Date(dto.startTime) : undefined;
    const endTime = dto.endTime !== undefined ? new Date(dto.endTime) : undefined;
    const sameTimes =
      (startTime === undefined || startTime.getTime() === assessment.startTime.getTime()) &&
      (endTime === undefined || endTime.getTime() === assessment.endTime?.getTime());

    // Reenvio de uma edição já aplicada: a resposta do primeiro envio se perdeu.
    if (
      assessment.revision === dto.knownRevision + 1 &&
      sameFaults(assessment.items, wanted) &&
      sameTimes
    ) {
      return {
        assessmentId: id,
        revision: assessment.revision,
        score: assessment.score ?? 0,
        participantStatus: participant.status,
        startTime: assessment.startTime.toISOString(),
      };
    }

    if (participant.training.status !== 'EM_ANDAMENTO') {
      throw new AssessmentEditRefusedException(
        HttpStatus.CONFLICT,
        EDIT_REFUSAL_SESSION_CLOSED,
        'Este treinamento não está em andamento: a avaliação não pode mais ser corrigida.',
      );
    }
    if (participant.status === 'EM_AVALIACAO') {
      throw new AssessmentEditRefusedException(
        HttpStatus.CONFLICT,
        EDIT_REFUSAL_IN_REASSESSMENT,
        'Este participante está em reavaliação.',
      );
    }
    if (assessment.revision !== dto.knownRevision) {
      throw new AssessmentEditRefusedException(
        HttpStatus.CONFLICT,
        EDIT_REFUSAL_REVISION_CONFLICT,
        'A avaliação mudou no servidor desde que você a abriu.',
      );
    }

    // Só confere quando o horário veio: um registro antigo esquisito não pode
    // travar a correção das faltas.
    if (startTime !== undefined || endTime !== undefined) {
      const effectiveStart = startTime ?? assessment.startTime;
      const effectiveEnd = endTime ?? assessment.endTime;
      if (effectiveEnd && effectiveEnd.getTime() <= effectiveStart.getTime()) {
        throw new BadRequestException('A hora de término precisa ser depois da hora de início');
      }
    }

    const noteIds = [...new Set(wanted.map((item) => item.infractionNoteId))];
    const found = await this.prisma.infractionNote.findMany({
      where: { id: { in: noteIds } },
      select: { id: true },
    });
    if (found.length !== noteIds.length) {
      throw new BadRequestException('Uma ou mais notas da avaliação não existem');
    }

    // Os arquivos só saem do Storage depois do commit: o banco nunca aponta
    // para um arquivo que já foi apagado.
    const certificatePath = participant.certificate?.pdfUrl?.split('/certificates/')[1];
    const reportPath = assessment.reportPdfUrl?.split('/reports/')[1];

    const result = await this.prisma.$transaction(async (tx) => {
      // Trava a linha do participante até o commit, só se ele continua sem
      // reavaliação e o treinamento em andamento: sem isto, uma reserva de
      // reavaliação (ou a conclusão do treinamento) que chegasse entre a leitura
      // e a gravação seria desfeita pelo `applyScore`.
      const locked = await tx.trainingParticipant.updateMany({
        where: {
          id: participant.id,
          status: { not: 'EM_AVALIACAO' },
          training: { status: 'EM_ANDAMENTO' },
        },
        data: { assignedConsultantId: null },
      });
      if (locked.count === 0) {
        const now = await tx.trainingParticipant.findUnique({
          where: { id: participant.id },
          select: { status: true, training: { select: { status: true } } },
        });
        if (now?.training.status !== 'EM_ANDAMENTO') {
          throw new AssessmentEditRefusedException(
            HttpStatus.CONFLICT,
            EDIT_REFUSAL_SESSION_CLOSED,
            'Este treinamento não está em andamento: a avaliação não pode mais ser corrigida.',
          );
        }
        throw new AssessmentEditRefusedException(
          HttpStatus.CONFLICT,
          EDIT_REFUSAL_IN_REASSESSMENT,
          'Este participante está em reavaliação.',
        );
      }

      // Gravação condicional: se outro envio mudou a revisão entre a leitura e
      // aqui, não sobrescreve.
      const claimed = await tx.practicalAssessment.updateMany({
        where: { id, revision: dto.knownRevision },
        data: { revision: { increment: 1 } },
      });
      if (claimed.count === 0) {
        throw new AssessmentEditRefusedException(
          HttpStatus.CONFLICT,
          EDIT_REFUSAL_REVISION_CONFLICT,
          'A avaliação mudou no servidor desde que você a abriu.',
        );
      }

      await tx.assessmentItem.deleteMany({ where: { assessmentId: id } });
      await tx.assessmentItem.createMany({
        data: wanted.map((item) => ({ assessmentId: id, ...item })),
      });
      const items = await tx.assessmentItem.findMany({
        where: { assessmentId: id },
        include: { infractionNote: { include: { infraction: { include: { category: true } } } } },
      });
      await this.applyScore(tx, id, items, participant.id);

      // A nota (ou o horário) mudou: o que foi gerado antes não vale mais.
      await tx.certificate.deleteMany({ where: { trainingParticipantId: participant.id } });
      await tx.practicalAssessment.update({
        where: { id },
        data: {
          reportPdfUrl: null,
          reportGeneratedAt: null,
          ...(startTime !== undefined ? { startTime } : {}),
          ...(endTime !== undefined ? { endTime } : {}),
        },
      });

      const saved = await tx.practicalAssessment.findUniqueOrThrow({
        where: { id },
        select: { score: true, revision: true, startTime: true },
      });
      const score = saved.score ?? 0;
      return {
        assessmentId: id,
        revision: saved.revision,
        score,
        participantStatus: getApprovalStatus(score) as string,
        startTime: saved.startTime.toISOString(),
      };
    }, SYNC_TRANSACTION_OPTIONS);

    for (const [bucket, path] of [
      ['certificates', certificatePath],
      ['reports', reportPath],
    ] as const) {
      if (path) {
        await this.storage.delete(bucket, path).catch((error: unknown) => {
          this.logger.warn(`Não foi possível apagar ${bucket}/${path}: ${String(error)}`);
        });
      }
    }

    return result;
  }

  /** Um id que não existe é 404, e não o 500 do `findUniqueOrThrow` (Fase 8D-1). */
  async findOne(id: string) {
    const assessment = await this.prisma.practicalAssessment.findUnique({
      where: { id },
      include: {
        items: {
          include: {
            infractionNote: {
              include: { infraction: { include: { category: true } } },
            },
          },
        },
      },
    });
    if (!assessment) throw new NotFoundException('Avaliação não encontrada');
    return assessment;
  }

  /**
   * Corrige a data e os horários de uma avaliação já salva (só ADMIN). Serve
   * para quando a nota é lançada depois da avaliação: o relatório deve mostrar
   * quando ela aconteceu, não quando foi digitada. Nota, faltas e status do
   * participante não mudam; o PDF já gerado só muda quando for gerado de novo.
   *
   * Sobe a `revision` (02/12/2026): a edição pelo app leva o horário, e uma
   * edição montada sobre o horário antigo seria aceita e desfaria esta
   * correção. Com a revisão nova, ela é recusada e o app baixa de novo.
   */
  async updateTimes(id: string, dto: UpdateAssessmentTimesDto) {
    const date = new Date(dto.date);
    // `new Date('2026-02-31')` vira 3 de março: confere que o dia existe.
    if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== dto.date) {
      throw new BadRequestException('Data inválida');
    }
    const startTime = new Date(dto.startTime);
    const endTime = dto.endTime ? new Date(dto.endTime) : null;
    if (endTime && endTime.getTime() <= startTime.getTime()) {
      throw new BadRequestException('A hora de término precisa ser depois da hora de início');
    }

    const existing = await this.prisma.practicalAssessment.findUnique({
      where: { id },
      select: { id: true },
    });
    if (!existing) throw new NotFoundException('Avaliação não encontrada');

    return this.prisma.practicalAssessment.update({
      where: { id },
      data: { date, startTime, endTime, revision: { increment: 1 } },
      select: { id: true, date: true, startTime: true, endTime: true },
    });
  }

  /** Retorna avaliação existente do participante, ou null se não houver */
  findByParticipant(trainingParticipantId: string) {
    return this.prisma.practicalAssessment.findUnique({
      where: { trainingParticipantId },
      include: {
        // Quem avaliou: a visualização da avaliação no web mostra o nome.
        consultant: { select: { id: true, name: true } },
        items: {
          include: {
            infractionNote: {
              include: { infraction: { include: { category: true } } },
            },
          },
        },
      },
    });
  }

  async assignParticipants(dto: AssignParticipantsDto, consultantIdFromJwt?: string, userId?: string) {
    const consultantId = await this.resolveConsultantId(consultantIdFromJwt, userId);
    // Ids repetidos no pedido contam uma vez só (Fase 8D-1).
    const ids = [...new Set(dto.participantIds)];
    const records = await this.prisma.trainingParticipant.findMany({
      where: { id: { in: ids } },
      include: { training: { select: { status: true } } },
    });

    if (records.length !== ids.length) {
      throw new ConflictException('Um ou mais participantes não foram encontrados');
    }

    // As regras que as telas do app e do web já aplicam (Fase 8D-1): só com
    // o treinamento em andamento, e só quem tem a parte prática.
    if (records.some((r) => r.training.status !== 'EM_ANDAMENTO')) {
      throw new ConflictException('Só dá para atribuir participantes com o treinamento em andamento');
    }
    if (records.some((r) => r.participationType === 'SOMENTE_TEORICA')) {
      throw new ConflictException('Participantes somente da parte teórica não têm avaliação prática');
    }

    // Participantes aprovados não podem ser reatribuídos
    const alreadyApproved = records.filter((r) => r.status === 'APROVADO');
    if (alreadyApproved.length > 0) {
      throw new ConflictException('Participantes aprovados não podem ser reavaliados');
    }

    // Participantes em avaliação com outro consultor não podem ser roubados
    const alreadyAssignedToOther = records.filter(
      (r) => r.status === 'EM_AVALIACAO' && r.assignedConsultantId !== consultantId,
    );
    if (alreadyAssignedToOther.length > 0) {
      throw new ConflictException(
        'Um ou mais participantes já estão em avaliação com outro consultor',
      );
    }

    // A gravação confere as mesmas condições de novo: entre a leitura e aqui,
    // outro aparelho pode ter atribuído alguém. Se não pegar todos, a
    // transação desfaz o que pegou (Fase 8D-1).
    await this.prisma.$transaction(async (tx) => {
      const { count } = await tx.trainingParticipant.updateMany({
        where: {
          id: { in: ids },
          status: { not: 'APROVADO' },
          OR: [{ status: { not: 'EM_AVALIACAO' } }, { assignedConsultantId: consultantId }],
        },
        data: { assignedConsultantId: consultantId, status: 'EM_AVALIACAO' },
      });
      if (count !== ids.length) {
        throw new ConflictException(
          'Um ou mais participantes já estão em avaliação com outro consultor',
        );
      }
    });

    return { assigned: ids.length };
  }

  /**
   * Confirma as reservas que o app fez sem internet (01/12/2026). Cada item é
   * aceito só se o participante continua livre e com a mesma avaliação que o
   * aparelho viu; senão é recusado com um código, e o consultor é avisado. A
   * recusa de um item não afeta os outros.
   */
  async assignOffline(
    dto: AssignOfflineDto,
    consultantIdFromJwt?: string,
    userId?: string,
  ): Promise<OfflineClaimResult[]> {
    const consultantId = await this.resolveConsultantId(consultantIdFromJwt, userId);

    // Em sequência, e não em paralelo como o `sync`: são poucos itens.
    const results = new Map<string, OfflineClaimResult | null>();
    for (const claim of dto.claims) {
      // Ids repetidos no pedido contam uma vez só: vale o primeiro.
      if (results.has(claim.participantId)) continue;
      try {
        results.set(claim.participantId, await this.claimOne(claim, consultantId));
      } catch (error) {
        // Erro inesperado num item não derruba o lote. O item fica de fora da
        // resposta (e não como `rejected`): o app trata `rejected` como
        // definitivo e o item ausente como "tenta de novo". Repetidos do mesmo
        // id não são refeitos neste pedido.
        results.set(claim.participantId, null);
        this.logger.error(
          `Falha ao confirmar a reserva offline do participante ${claim.participantId}`,
          error instanceof Error ? error.stack : String(error),
        );
      }
    }
    return [...results.values()].filter((r): r is OfflineClaimResult => r !== null);
  }

  /** Uma reserva offline. A recusa é um resultado, e não uma exceção. */
  private claimOne(claim: OfflineClaimDto, consultantId: string): Promise<OfflineClaimResult> {
    const { participantId } = claim;
    const accepted: OfflineClaimResult = { participantId, status: 'fulfilled' };
    const refused = (code: keyof typeof ASSIGN_REFUSAL_MESSAGES): OfflineClaimResult => ({
      participantId,
      status: 'rejected',
      error: ASSIGN_REFUSAL_MESSAGES[code],
      code,
    });

    return this.prisma.$transaction(async (tx) => {
      const participant = await tx.trainingParticipant.findUnique({
        where: { id: participantId },
        select: {
          status: true,
          assignedConsultantId: true,
          participationType: true,
          training: { select: { status: true } },
          assessment: { select: { startTime: true } },
        },
      });
      if (!participant) return refused(ASSIGN_REFUSAL_NOT_FOUND);

      // Reenvio: a reserva já foi aceita e a resposta se perdeu, ou o pedido
      // online deu timeout no aparelho mas chegou aqui. Não há o que gravar.
      if (
        participant.status === 'EM_AVALIACAO' &&
        participant.assignedConsultantId === consultantId
      ) {
        return accepted;
      }

      if (participant.participationType === 'SOMENTE_TEORICA') {
        return refused(ASSIGN_REFUSAL_NOT_ASSESSABLE);
      }

      // Sessão concluída é aceita, pelo mesmo motivo do `syncOne`: o ADMIN
      // concluir no fim do dia não pode derrubar uma avaliação de campo.
      const trainingStatus = participant.training.status;
      if (!OFFLINE_CLAIM_SESSION_STATUSES.includes(trainingStatus)) {
        return refused(ASSIGN_REFUSAL_SESSION_CLOSED);
      }

      if (participant.status === 'EM_AVALIACAO') return refused(ASSIGN_REFUSAL_TAKEN);
      if (participant.status === 'APROVADO') return refused(ASSIGN_REFUSAL_ALREADY_ASSESSED);

      // A avaliação de agora tem de ser a que o aparelho viu: senão outro
      // consultor avaliou (ou reavaliou, mesmo que de novo "Não Recomendado")
      // no meio do caminho, e a dele não pode ser sobrescrita.
      const current = participant.assessment?.startTime ?? null;
      const known = claim.knownAssessmentStartTime
        ? new Date(claim.knownAssessmentStartTime)
        : null;
      if (current?.getTime() !== known?.getTime()) {
        return refused(ASSIGN_REFUSAL_ALREADY_ASSESSED);
      }

      // A gravação confere de novo tudo o que foi lido: entre a leitura e
      // aqui, outro aparelho pode ter atribuído ou avaliado (Fase 8D-1).
      const { count } = await tx.trainingParticipant.updateMany({
        where: {
          id: participantId,
          status: participant.status,
          assignedConsultantId: participant.assignedConsultantId,
          training: { status: { in: OFFLINE_CLAIM_SESSION_STATUSES } },
          assessment: { is: current ? { startTime: current } : null },
        },
        data: { status: 'EM_AVALIACAO', assignedConsultantId: consultantId },
      });
      if (count === 1) return accepted;

      // Perdeu a corrida. Se foi para um reenvio do próprio consultor (o
      // primeiro pedido deu timeout no aparelho e ainda estava no ar), a
      // reserva é dele: recusar faria o app oferecer o descarte da avaliação.
      const now = await tx.trainingParticipant.findUnique({
        where: { id: participantId },
        select: { status: true, assignedConsultantId: true },
      });
      const mine = now?.status === 'EM_AVALIACAO' && now.assignedConsultantId === consultantId;
      return mine ? accepted : refused(ASSIGN_REFUSAL_TAKEN);
    }, SYNC_TRANSACTION_OPTIONS);
  }

  /**
   * Libera participantes em avaliação (o "Desatribuir" do app mobile). O
   * consultor só libera os que estão com ele; o ADMIN libera os de qualquer
   * consultor (Fase 6B do app) e não precisa ter perfil de consultor. O
   * participante volta ao status de antes da atribuição: `PENDENTE` se nunca
   * foi avaliado, ou o status da nota da avaliação anterior numa reavaliação.
   */
  async unassignParticipants(
    dto: AssignParticipantsDto,
    consultantIdFromJwt?: string,
    userId?: string,
    role?: string,
  ) {
    const isAdmin = role === 'ADMIN';
    const consultantId = isAdmin
      ? undefined
      : await this.resolveConsultantId(consultantIdFromJwt, userId);
    // Ids repetidos no pedido contam uma vez só (Fase 8D-1).
    const ids = [...new Set(dto.participantIds)];
    const records = await this.prisma.trainingParticipant.findMany({
      where: { id: { in: ids } },
      include: { assessment: { select: { score: true } } },
    });

    if (records.length !== ids.length) {
      throw new ConflictException('Um ou mais participantes não foram encontrados');
    }

    if (isAdmin) {
      if (records.some((r) => r.status !== 'EM_AVALIACAO')) {
        throw new ConflictException('Um ou mais participantes não estão em avaliação');
      }
    } else {
      const notMine = records.filter(
        (r) => r.status !== 'EM_AVALIACAO' || r.assignedConsultantId !== consultantId,
      );
      if (notMine.length > 0) {
        throw new ConflictException('Um ou mais participantes não estão atribuídos a você');
      }
    }

    // Cada liberação confere de novo que o participante continua como foi
    // lido: no meio do caminho, outro pedido pode tê-lo liberado, avaliado ou
    // removido. Aí a transação desfaz tudo, com 409 em vez de 500 (Fase 8D-1).
    await this.prisma.$transaction(async (tx) => {
      for (const r of records) {
        const { count } = await tx.trainingParticipant.updateMany({
          where: { id: r.id, status: 'EM_AVALIACAO', assignedConsultantId: r.assignedConsultantId },
          data: {
            assignedConsultantId: null,
            status: statusAfterRelease(r.assessment?.score),
          },
        });
        if (count !== 1) {
          throw new ConflictException(
            'Um ou mais participantes mudaram de situação. Atualize a lista e tente de novo.',
          );
        }
      }
    });

    return { unassigned: records.length };
  }
}
