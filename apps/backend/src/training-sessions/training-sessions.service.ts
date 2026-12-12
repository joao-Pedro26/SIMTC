import { BadRequestException, Injectable, ForbiddenException, NotFoundException } from '@nestjs/common';
import * as fs from 'fs';
import { PrismaService } from '../prisma/prisma.service';
import { EmailService } from '../email/email.service';
import { StorageService } from '../storage/storage.service';
import { JwtPayload, TrainingSessionParticipantStats } from '@simtc/shared-types';
import { CreateTrainingSessionDto } from './dto/create-training-session.dto';
import { UpdateTrainingSessionDto } from './dto/update-training-session.dto';
import { PaginationDto } from '../common/dto/pagination.dto';
import { deleteOrphanedParticipants } from '../participants/participant-cleanup.util';
import { SIGNATURE_BUCKET } from '../participants/signature.constants';
import { withPublicParticipant } from '../participants/participant-view.util';
import {
  releaseHeldParticipants,
  releaseParticipantsOfConsultants,
} from '../participants/participant-release.util';

@Injectable()
export class TrainingSessionsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly email: EmailService,
    private readonly storage: StorageService,
  ) {}

  /** ADMIN vê todas as sessões; CONSULTANT vê apenas as suas */
  async findAll(user: JwtPayload, pagination: PaginationDto) {
    const where: Record<string, unknown> =
      user.role === 'CONSULTANT'
        ? { consultants: { some: { consultantId: user.consultantId } } }
        : {};

    if (pagination.companyId) {
      where.companyId = pagination.companyId;
    }

    if (pagination.from) {
      // Sessão sem data também entra: ela alimenta o grupo "Outras" do app, que
      // existe para nenhuma sessão sumir da tela do consultor.
      where.OR = [
        { date: { gte: new Date(pagination.from) } },
        { date: null },
      ];
    }

    const page = pagination.page ?? 1;
    const limit = pagination.limit ?? 20;
    const skip = (page - 1) * limit;

    const [data, total] = await Promise.all([
      this.prisma.trainingSession.findMany({
        where,
        include: {
          // `logoUrl` é o logo do card de sessão do app mobile (bucket público,
          // carrega sem token).
          company: { select: { id: true, name: true, logoUrl: true } },
          course: { select: { id: true, name: true } },
          responsibleConsultant: { select: { id: true, name: true } },
        },
        orderBy: { createdAt: 'desc' },
        skip,
        take: limit,
      }),
      this.prisma.trainingSession.count({ where }),
    ]);

    const stats = await this.participantStatsBySession(data.map((s) => s.id));

    return {
      data: data.map((session) => ({
        ...session,
        participantStats:
          stats.get(session.id) ?? { total: 0, assessable: 0, assessed: 0 },
      })),
      total,
      page,
      limit,
      totalPages: Math.ceil(total / limit),
    };
  }

  /**
   * Conta os participantes das sessões da página numa única query.
   *
   * O app mobile precisa de "X de Y avaliados" no card da Home; buscar o
   * detalhe de cada sessão seria N+1 numa tela que abre em 4G.
   */
  private async participantStatsBySession(sessionIds: string[]) {
    const stats = new Map<string, TrainingSessionParticipantStats>();
    if (sessionIds.length === 0) return stats;

    const rows = await this.prisma.trainingParticipant.groupBy({
      by: ['trainingSessionId', 'status', 'participationType'],
      where: { trainingSessionId: { in: sessionIds } },
      _count: { _all: true },
    });

    for (const row of rows) {
      const current =
        stats.get(row.trainingSessionId) ?? { total: 0, assessable: 0, assessed: 0 };
      const count = row._count._all;

      current.total += count;
      if (row.participationType === 'TEORICA_E_PRATICA') {
        current.assessable += count;
        if (row.status === 'APROVADO' || row.status === 'NAO_RECOMENDADO') {
          current.assessed += count;
        }
      }

      stats.set(row.trainingSessionId, current);
    }

    return stats;
  }

  /**
   * Resposta da API: o `participant` de cada inscrição sai sem o caminho da
   * assinatura (só `hasSignature`). Uso interno usa `loadTrainingSession`.
   */
  async findTrainingSessionById(id: string, user?: JwtPayload) {
    const session = await this.loadTrainingSession(id, user);
    return { ...session, participants: session.participants.map(withPublicParticipant) };
  }

  private async loadTrainingSession(id: string, user?: JwtPayload) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      include: {
        company: true,
        course: true,
        responsibleConsultant: true,
        consultants: { include: { consultant: true } },
        participants: {
          include: {
            participant: true,
            assessment: true,
            certificate: true,
            assignedConsultant: { select: { id: true, name: true } },
          },
        },
      },
    });

    if (!session) {
      throw new NotFoundException('Sessão de treinamento não encontrada');
    }

    // CONSULTANT só pode ver o detalhe de uma sessão à qual está atribuído.
    // (chamadas internas — cancelSession/updateSession/deleteSession — não passam
    // `user`, então continuam sem essa checagem, pois já são restritas a ADMIN.)
    if (user?.role === 'CONSULTANT') {
      const isAssigned = session.consultants.some(
        (c) => c.consultantId === user.consultantId,
      );
      if (!isAssigned) {
        throw new ForbiddenException('Você não tem acesso a este treinamento');
      }
    }

    return session;
  }

  /**
   * Só ADMIN ou o consultor responsável pela sessão podem iniciar/concluir
   * (regras de negócio). Devolve o status, que decide se a passagem vale.
   */
  private async assertCanManageLifecycle(id: string, user?: JwtPayload) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      select: { responsibleConsultantId: true, status: true },
    });
    if (!session) {
      throw new NotFoundException('Sessão de treinamento não encontrada');
    }
    if (user && user.role !== 'ADMIN' && session.responsibleConsultantId !== user.consultantId) {
      throw new ForbiddenException(
        'Somente o consultor responsável por este treinamento pode iniciá-lo ou concluí-lo',
      );
    }
    return session.status;
  }

  /** Só um treinamento planejado é iniciado: iniciar um concluído o reabriria (Fase 8D-1). */
  async start(id: string, user?: JwtPayload) {
    const status = await this.assertCanManageLifecycle(id, user);
    if (status !== 'PLANEJADO') {
      throw new ForbiddenException('Só dá para iniciar um treinamento planejado');
    }
    return this.prisma.trainingSession.update({
      where: { id },
      data: { status: 'EM_ANDAMENTO' },
    });
  }

  /** Só um treinamento em andamento é concluído (Fase 8D-1). */
  async complete(id: string, user?: JwtPayload) {
    const status = await this.assertCanManageLifecycle(id, user);
    if (status !== 'EM_ANDAMENTO') {
      throw new ForbiddenException('Só dá para concluir um treinamento em andamento');
    }
    return this.prisma.trainingSession.update({
      where: { id },
      data: { status: 'CONCLUIDO' },
    });
  }

  async findByQrToken(qrCodeToken: string) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { qrCodeToken },
      include: {
        course: { select: { name: true } },
        company: { select: { name: true } },
        responsibleConsultant: { select: { name: true } },
      },
    });

    if (!session) {
      throw new NotFoundException('Sessão de treinamento não encontrada');
    }

    return session;
  }

  async createTrainingSession(dto: CreateTrainingSessionDto) {
    const consultantsIds = [
      dto.responsibleConsultantId,
      ...(dto.additionalConsultantsIds ?? []),
    ].filter((id, index, self) => self.indexOf(id) === index);

    const session = await this.prisma.$transaction(async (tx) => {
      const trainingSession = await tx.trainingSession.create({
        data: {
          companyId: dto.companyId,
          courseId: dto.courseId,
          responsibleConsultantId: dto.responsibleConsultantId,
          city: dto.city,
          state: dto.state,
          date: dto.date ? new Date(dto.date) : undefined,
          participantCount: dto.participantCount,
          notes: dto.notes,
        },
      });

      await tx.sessionConsultant.createMany({
        data: consultantsIds.map((consultantId) => ({
          trainingSessionId: trainingSession.id,
          consultantId,
        })),
      });

      return tx.trainingSession.findUnique({
        where: { id: trainingSession.id },
        include: {
          company: { select: { id: true, name: true, contacts: { select: { name: true, email: true } } } },
          course: { select: { id: true, name: true } },
          responsibleConsultant: { select: { id: true, name: true } },
          consultants: { include: { consultant: { select: { id: true, name: true } } } },
        },
      });
    });

    if (session) {
      const company = session.company as { id: string; name: string; contacts: { name: string; email: string }[] };
      const promises = company.contacts.map((contact) =>
        this.email
          .sendTrainingScheduled(
            contact.email,
            contact.name,
            session.course!.name,
            company.name,
            session.city,
            session.state,
            session.date,
          )
          .catch((err) => console.error(`Falha ao notificar contato ${contact.email} sobre treinamento agendado:`, err)),
      );
      await Promise.allSettled(promises);
    }

    return session;
  }

 /**
  * Apaga o treinamento e tudo o que pertence só a ele (participantes,
  * avaliações, certificados). As linhas do banco já eram limpas
  * corretamente aqui antes desta mudança; o que faltava era apagar os
  * arquivos PDF de fato (buckets `reports`/`certificates` no Supabase
  * Storage) referenciados por `reportPdfUrl`/`pdfUrl` — sem isso, o
  * arquivo ficava órfão no storage para sempre mesmo com a linha do banco
  * já apagada. A exclusão do storage roda depois da transação do banco
  * ter sucesso, best-effort (`.catch(() => null)`, mesmo padrão de
  * certificates.service.ts): falha ao apagar um PDF não desfaz nem impede
  * a exclusão do treinamento.
  *
  * `BulkOperationJob` (feature de ações em lote) também tem FK para
  * `trainingSessionId` sem cascade — apagar a sessão sem limpar essas
  * linhas antes quebrava com violação de FK sempre que o treinamento já
  * tinha algum job em lote (excluir/enviar e-mail/baixar ZIP) registrado.
  * Um job de `DOWNLOAD_ZIP` concluído também pode ter deixado um arquivo
  * temporário (`resultFilePath`, fora do Supabase Storage, em
  * `os.tmpdir()`) ainda não baixado/apagado — removido best-effort junto
  * com o resto, mesmo padrão dos PDFs.
  *
  * O cadastro de `Participant` (CPF, compartilhado entre treinamentos) só é
  * apagado junto se a pessoa não estiver mais inscrita em NENHUM outro
  * treinamento — decisão do cliente 30/08/2026, ver
  * `deleteOrphanedParticipants` em `participant-cleanup.util.ts`.
  */
 async deleteSession(id: string) {
  const session = await this.loadTrainingSession(id);

  const participants = await this.prisma.trainingParticipant.findMany({
    where: { trainingSessionId: id },
    include: { assessment: true, certificate: true },
  });

  const bulkJobs = await this.prisma.bulkOperationJob.findMany({
    where: { trainingSessionId: id },
    select: { resultFilePath: true },
  });

  let signaturePaths: string[] = [];
  await this.prisma.$transaction(async (tx) => {
    const assessmentIds = participants
      .filter((p) => p.assessment)
      .map((p) => p.assessment!.id);

    if (assessmentIds.length > 0) {
      await tx.assessmentItem.deleteMany({ where: { assessmentId: { in: assessmentIds } } });
      await tx.practicalAssessment.deleteMany({ where: { id: { in: assessmentIds } } });
    }

    const participantIds = participants.map((p) => p.id);
    await tx.certificate.deleteMany({ where: { trainingParticipantId: { in: participantIds } } });
    await tx.trainingParticipant.deleteMany({ where: { trainingSessionId: id } });
    await tx.sessionConsultant.deleteMany({ where: { trainingSessionId: id } });
    await tx.bulkOperationJob.deleteMany({ where: { trainingSessionId: id } });

    const result = await tx.trainingSession.delete({ where: { id } });
    signaturePaths = await deleteOrphanedParticipants(tx, participants.map((p) => p.participantId));
    return result;
  });

  const reportPaths = participants
    .map((p) => p.assessment?.reportPdfUrl)
    .filter((url): url is string => !!url)
    .map((url) => url.split('/reports/')[1])
    .filter((path): path is string => !!path);

  // A lista de presença também mora no bucket `reports`.
  const attendanceListPath = session.attendanceListUrl?.split('/reports/')[1];
  if (attendanceListPath) reportPaths.push(attendanceListPath);

  const certificatePaths = participants
    .map((p) => p.certificate?.pdfUrl)
    .filter((url): url is string => !!url)
    .map((url) => url.split('/certificates/')[1])
    .filter((path): path is string => !!path);

  await Promise.allSettled(reportPaths.map((path) => this.storage.delete('reports', path)));
  await Promise.allSettled(certificatePaths.map((path) => this.storage.delete('certificates', path)));
  await Promise.all(
    signaturePaths.map((path) => this.storage.delete(SIGNATURE_BUCKET, path).catch(() => null)),
  );

  for (const job of bulkJobs) {
    if (job.resultFilePath) {
      fs.unlink(job.resultFilePath, () => {});
    }
  }
}

  async cancelSession(id: string) {
    const session = await this.loadTrainingSession(id);
    if (session.status === 'CONCLUIDO') {
      throw new ForbiddenException('Não é possível cancelar um treinamento já concluído');
    }
    if (session.status === 'CANCELADO') {
      throw new ForbiddenException('Treinamento já está cancelado');
    }
    // Quem estava em avaliação é liberado junto: numa sessão cancelada, ficaria
    // "em avaliação" para sempre (Fase 8D-1).
    return this.prisma.$transaction(async (tx) => {
      const cancelled = await tx.trainingSession.update({
        where: { id },
        data: { status: 'CANCELADO' },
      });
      await releaseHeldParticipants(tx, { trainingSessionId: id });
      return cancelled;
    });
  }

  /** Sessão concluída ou cancelada não muda mais: nem os dados, nem os consultores. */
  private assertEditable(status: string) {
    if (status === 'CONCLUIDO' || status === 'CANCELADO') {
      throw new ForbiddenException('Não é possível editar um treinamento concluído ou cancelado');
    }
  }

  /**
   * Os consultores da sessão, no formato que o detalhe (`GET :id`) já devolve
   * em `consultants`, mais quem é o responsável. É a resposta das duas rotas
   * de consultor do app mobile.
   */
  private async consultantsOf(id: string, responsibleConsultantId: string | null) {
    const consultants = await this.prisma.sessionConsultant.findMany({
      where: { trainingSessionId: id },
      include: { consultant: { select: { id: true, name: true, email: true } } },
      orderBy: { consultant: { name: 'asc' } },
    });
    return { responsibleConsultantId, consultants };
  }

  /**
   * Põe um consultor na sessão (app mobile, Fase 6B). Repetir o pedido não é
   * erro: o app manda um consultor por vez e pode reenviar depois de uma
   * resposta que se perdeu.
   */
  async addConsultant(id: string, consultantId: string) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      select: { status: true, responsibleConsultantId: true },
    });
    if (!session) {
      throw new NotFoundException('Sessão de treinamento não encontrada');
    }
    this.assertEditable(session.status);

    const consultant = await this.prisma.consultant.findUnique({
      where: { id: consultantId },
      select: { active: true },
    });
    if (!consultant) {
      throw new NotFoundException('Consultor não encontrado');
    }
    if (!consultant.active) {
      throw new BadRequestException('Consultor inativo não pode entrar em um treinamento');
    }

    await this.prisma.sessionConsultant.upsert({
      where: { trainingSessionId_consultantId: { trainingSessionId: id, consultantId } },
      create: { trainingSessionId: id, consultantId },
      update: {},
    });

    return this.consultantsOf(id, session.responsibleConsultantId);
  }

  /**
   * Tira um consultor da sessão (app mobile, Fase 6B) e, na mesma transação,
   * libera quem estava em avaliação com ele. O responsável não sai por aqui:
   * trocar o responsável é do painel (`PATCH :id`). Tirar quem já não estava
   * não é erro.
   */
  async removeConsultant(id: string, consultantId: string) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      select: { status: true, responsibleConsultantId: true },
    });
    if (!session) {
      throw new NotFoundException('Sessão de treinamento não encontrada');
    }
    this.assertEditable(session.status);

    if (session.responsibleConsultantId === consultantId) {
      throw new BadRequestException(
        'O consultor responsável não pode ser removido do treinamento. Troque o responsável antes.',
      );
    }

    await this.prisma.$transaction(async (tx) => {
      await tx.sessionConsultant.deleteMany({ where: { trainingSessionId: id, consultantId } });
      await releaseParticipantsOfConsultants(tx, id, [consultantId]);
    });

    return this.consultantsOf(id, session.responsibleConsultantId);
  }

  async updateSession (id: string, dto: UpdateTrainingSessionDto) {
    const session = await this.loadTrainingSession(id);

    this.assertEditable(session.status);

    return this.prisma.$transaction(async (tx) => {
      if(dto.additionalConsultantsIds !== undefined) {
        await tx.sessionConsultant.deleteMany({ where: { trainingSessionId: id} });

        const allConsultantIds = [
          dto.responsibleConsultantId ?? session.responsibleConsultantId,
          ...dto.additionalConsultantsIds,
        ].filter((cid, index, self): cid is string => Boolean(cid) && self.indexOf(cid) === index);

        await tx.sessionConsultant.createMany({
          data: allConsultantIds.map((consultantId) => ({
            trainingSessionId: id,
            consultantId,
          })),
        });

        // Quem ficou de fora da lista nova saiu da sessão: os participantes
        // que estavam em avaliação com ele são liberados (Fase 6B).
        const removedIds = session.consultants
          .map((link) => link.consultantId)
          .filter((consultantId) => !allConsultantIds.includes(consultantId));
        await releaseParticipantsOfConsultants(tx, id, removedIds);
      }

      return tx.trainingSession.update({
      where: { id },
      data: {
        companyId: dto.companyId,
        courseId: dto.courseId,
        responsibleConsultantId: dto.responsibleConsultantId,
        city: dto.city,
        state: dto.state,
        date: dto.date ? new Date(dto.date) : undefined,
        participantCount: dto.participantCount,
        notes: dto.notes,
      },
      include: {
        company: { select: { id: true, name: true } },
        course: { select: { id: true, name: true } },
        responsibleConsultant: { select: { id: true, name: true } },
        consultants: { include: { consultant: { select: { id: true, name: true } } } },
      },
    });
    })
  }
}

