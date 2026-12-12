import { Injectable, ForbiddenException, NotFoundException, BadRequestException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../prisma/prisma.service';
import { JwtPayload } from '@simtc/shared-types';
import { toPublicParticipant, withPublicParticipant } from '../participants/participant-view.util';
import { PdfGeneratorService } from '../certificates/pdf-generator.service';
import { StorageService } from '../storage/storage.service';
import { attendanceListFileName } from '../certificates/document-names.util';
import { formatCalendarDate } from '../certificates/report-dates.util';
import { participantSignatureUrl } from '../certificates/signature-urls.util';
import { GenerateAttendanceListDto } from './dto/generate-attendance-list.dto';
// `p-limit` usa `export =` e o projeto não tem `esModuleInterop`: import default quebra em runtime.
import pLimit = require('p-limit');

/** Assinaturas pedidas ao Storage ao mesmo tempo (pequeno: o VPS é 1 vCPU). */
const SIGNATURE_URL_CONCURRENCY = 4;

/** Validade da URL assinada de download da lista, em segundos. */
const DOWNLOAD_URL_TTL_SECONDS = 300;

/** Máximo de pessoas devolvidas na busca por nome. */
const PARTICIPANT_SEARCH_LIMIT = 20;
const PARTICIPANT_SEARCH_MIN_NAME_LENGTH = 3;

const participantSearchInclude = {
  trainings: {
    include: {
      training: {
        select: {
          id: true,
          date: true,
          city: true,
          state: true,
          status: true,
          company: { select: { id: true, name: true } },
          course: { select: { id: true, name: true } },
        },
      },
      assessment: { select: { score: true } },
      certificate: { select: { id: true } },
    },
  },
} satisfies Prisma.ParticipantInclude;

@Injectable()
export class ReportsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly pdfGenerator: PdfGeneratorService,
    private readonly storage: StorageService,
  ) {}

  /**
   * Gera a lista de presença do treinamento só com os presentes marcados na tela.
   * Nome, ordem e assinatura vêm sempre do banco; a tela só diz quem estava.
   * A lista anterior só é apagada do Storage depois que o banco aponta para a nova.
   */
  async generateAttendanceList(id: string, dto: GenerateAttendanceListDto) {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      include: { company: true, course: true, responsibleConsultant: true },
    });
    if (!session) throw new NotFoundException('Treinamento não encontrado');
    if (session.status === 'CANCELADO') {
      throw new BadRequestException('Treinamento cancelado não gera lista de presença');
    }
    if (!session.date) throw new BadRequestException('Cadastre a data do treinamento');

    const ids = [...new Set(dto.trainingParticipantIds)];
    const present = await this.prisma.trainingParticipant.findMany({
      where: { trainingSessionId: id, id: { in: ids } },
      include: { participant: { select: { name: true, signaturePath: true } } },
    });
    if (present.length !== ids.length) {
      throw new BadRequestException(
        'Algum participante não pertence a este treinamento. Atualize a página e tente de novo.',
      );
    }

    const collator = new Intl.Collator('pt-BR');
    const sorted = [...present].sort((a, b) => collator.compare(a.participant.name, b.participant.name));

    const limit = pLimit(SIGNATURE_URL_CONCURRENCY);
    const rows = await Promise.all(
      sorted.map((tp, index) =>
        limit(async () => ({
          number: index + 1,
          name: tp.participant.name,
          signatureUrl: await participantSignatureUrl(this.storage, tp.participant.signaturePath),
        })),
      ),
    );

    const pdf = await this.pdfGenerator.renderAttendanceList({
      companyName: session.company.name,
      courseName: session.course.name,
      date: formatCalendarDate(session.date),
      location: `${session.city}/${session.state}`,
      theoryHours: `${session.course.theoryHours.toLocaleString('pt-BR')} ${session.course.theoryHours === 1 ? 'hora' : 'horas'}`,
      instructorName: session.responsibleConsultant?.name ?? null,
      items: dto.items,
      rows,
    });

    // Caminho novo a cada geração: o CDN do Supabase guarda a versão velha por ~1 h.
    const fileName = `${id}/lista-presenca-${Date.now()}.pdf`;
    const url = await this.storage.upload('reports', fileName, pdf, 'application/pdf');

    const attendanceListGeneratedAt = new Date();
    await this.prisma.trainingSession.update({
      where: { id },
      data: { attendanceListUrl: url, attendanceListGeneratedAt },
    });

    const oldPath = session.attendanceListUrl?.split('/reports/')[1];
    if (oldPath && oldPath !== fileName) await this.storage.delete('reports', oldPath).catch(() => null);

    return { attendanceListGeneratedAt };
  }

  async getAttendanceListDownloadUrl(id: string, user: JwtPayload): Promise<{ url: string }> {
    const session = await this.prisma.trainingSession.findUnique({
      where: { id },
      select: {
        companyId: true,
        date: true,
        attendanceListUrl: true,
        company: { select: { name: true } },
      },
    });
    if (!session) throw new NotFoundException('Treinamento não encontrado');
    if (user.role === 'CLIENT' && session.companyId !== user.companyId) {
      throw new ForbiddenException('Acesso negado');
    }
    const path = session.attendanceListUrl?.split('/reports/')[1];
    if (!path) throw new NotFoundException('Lista de presença ainda não gerada');

    const url = await this.storage.getSignedUrl(
      'reports',
      path,
      DOWNLOAD_URL_TTL_SECONDS,
      attendanceListFileName(session.date, session.company.name),
    );
    return { url };
  }

  /**
   * Busca o treinando por CPF (11 dígitos, com ou sem máscara) ou por parte do nome,
   * com os treinamentos dele do mais recente ao mais antigo (sem data por último).
   */
  async searchParticipants(q: string) {
    const digits = q.replace(/\D/g, '');
    let people;
    if (digits.length === 11) {
      const person = await this.prisma.participant.findUnique({
        where: { cpf: digits },
        include: participantSearchInclude,
      });
      people = person ? [person] : [];
    } else {
      const name = q.trim();
      if (name.length < PARTICIPANT_SEARCH_MIN_NAME_LENGTH) {
        throw new BadRequestException('Digite pelo menos 3 letras do nome ou o CPF completo');
      }
      people = await this.prisma.participant.findMany({
        where: { name: { contains: name, mode: 'insensitive' } },
        include: participantSearchInclude,
        orderBy: { name: 'asc' },
        take: PARTICIPANT_SEARCH_LIMIT,
      });
    }

    return people.map((person) => ({
      ...toPublicParticipant(person),
      trainings: [...person.trainings].sort((a, b) => {
        const da = a.training.date?.getTime();
        const db = b.training.date?.getTime();
        if (da === db) return 0;
        if (da === undefined) return 1;
        if (db === undefined) return -1;
        return db - da;
      }),
    }));
  }

  async getTrainingSessions(user: JwtPayload) {
    const where =
      user.role === 'CONSULTANT'
        ? { consultants: { some: { consultantId: user.consultantId } } }
        : user.role === 'CLIENT'
          ? { companyId: user.companyId }
          : {};

    return this.prisma.trainingSession.findMany({
      where,
      include: {
        company: true,
        course: true,
        responsibleConsultant: true,
        _count: {
          select: { participants: true },
        },
      },
      orderBy: { createdAt: 'desc' },
    });
  }

  async getSessionReport(id: string, user: JwtPayload) {
    const session = await this.prisma.trainingSession.findUniqueOrThrow({
      where: { id },
      include: {
        company: true,
        course: true,
        responsibleConsultant: true,
        consultants: { include: { consultant: true } },
        participants: {
          include: {
            participant: true,
            assessment: {
              include: {
                items: {
                  include: {
                    infractionNote: {
                      include: { infraction: { include: { category: true } } },
                    },
                  },
                },
              },
            },
            certificate: true,
          },
        },
      },
    });

    if (user.role === 'CLIENT') {
      if (session.companyId !== user.companyId) {
        throw new ForbiddenException('Acesso negado');
      }
    } else if (user.role === 'CONSULTANT') {
      const isAssigned = session.consultants.some(
        (c) => c.consultantId === user.consultantId,
      );
      if (!isAssigned) {
        throw new ForbiddenException('Você não tem acesso a este treinamento');
      }
    }

    return { ...session, participants: session.participants.map(withPublicParticipant) };
  }

  async getCompanyHistory(companyId: string, user: JwtPayload) {
    if (user.role === 'CLIENT' && user.companyId !== companyId) {
      throw new ForbiddenException('Acesso negado');
    }

    return this.prisma.trainingSession.findMany({
      where: { companyId },
      include: {
        course: true,
        _count: { select: { participants: true } },
      },
      orderBy: { createdAt: 'desc' },
    });
  }
}
