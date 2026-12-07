import { Injectable, NotFoundException, ForbiddenException } from '@nestjs/common';
import { PrismaService } from '../prisma/prisma.service';
import { PdfGeneratorService } from './pdf-generator.service';
import { documentFileName, sanitizeName } from './document-names.util';
import { StorageService } from '../storage/storage.service';
import { EmailService } from '../email/email.service';
import { SIGNATURE_BUCKET } from '../participants/signature.constants';
import { withPublicParticipant } from '../participants/participant-view.util';
import { findCourseCategories } from '../assessment-categories/course-categories.util';
import {
  formatCalendarDate,
  formatClock,
  formatLongDate,
  formatMonthYear,
} from './report-dates.util';
import {
  JwtPayload,
  calculateCategoryScore,
  calculateOverallScore,
  getApprovalLabel,
} from '@simtc/shared-types';

@Injectable()
export class CertificatesService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly pdfGenerator: PdfGeneratorService,
    private readonly storage: StorageService,
    private readonly email: EmailService,
  ) {}

  /**
   * Gera certificados PDF em lote para todos os participantes APROVADOS da sessão.
   * Fluxo: dados → template HTML → Puppeteer → Supabase Storage → Certificate record
   */
  async generateBatch(trainingSessionId: string) {
    const session = await this.prisma.trainingSession.findUniqueOrThrow({
      where: { id: trainingSessionId },
      include: {
        company: true,
        course: true,
        responsibleConsultant: true,
        participants: {
          where: {
            OR: [
              { status: 'APROVADO' },
              { participationType: 'SOMENTE_TEORICA' },
            ],
          },
          include: {
            participant: true,
            assessment: { include: { items: { include: { infractionNote: true } } } },
          },
        },
      },
    });

    const results = await Promise.allSettled(
      session.participants.map((tp) => this.generateOne(tp, session)),
    );

    return results.map((r, i) => ({
      participantId: session.participants[i].participantId,
      status: r.status,
      error: r.status === 'rejected' ? (r.reason as Error).message : undefined,
    }));
  }

  /**
   * Wrapper público de `generateOne`, usado pelos jobs em lote (envio de
   * e-mail / download ZIP) para gerar sob demanda o certificado de UM
   * participante específico, quando ele ainda não tem um gerado. Busca os
   * mesmos dados que `generateBatch` busca para a sessão inteira, mas só para
   * este participante.
   */
  async generateCertificateForParticipant(trainingParticipantId: string) {
    const tp = await this.prisma.trainingParticipant.findUniqueOrThrow({
      where: { id: trainingParticipantId },
      include: {
        participant: true,
        assessment: { include: { items: { include: { infractionNote: true } } } },
      },
    });
    const session = await this.prisma.trainingSession.findUniqueOrThrow({
      where: { id: tp.trainingSessionId },
      include: { company: true, course: true, responsibleConsultant: true },
    });
    return this.generateOne(tp, session);
  }

  /**
   * Wrapper público de `generateOneAssessmentReport`, mesma ideia do método
   * acima mas para o relatório de avaliação técnica. Lança erro claro se o
   * participante ainda não tem avaliação prática lançada (não tem como gerar
   * relatório de algo que não existe).
   */
  async generateReportForParticipant(trainingParticipantId: string) {
    const tp = await this.prisma.trainingParticipant.findUniqueOrThrow({
      where: { id: trainingParticipantId },
      include: {
        participant: true,
        assessment: {
          include: {
            consultant: true,
            items: {
              include: { infractionNote: { include: { infraction: { include: { category: true } } } } },
            },
          },
        },
      },
    });
    if (!tp.assessment) {
      throw new Error('Participante não possui avaliação técnica lançada');
    }
    const session = await this.prisma.trainingSession.findUniqueOrThrow({
      where: { id: tp.trainingSessionId },
      include: {
        company: true,
        course: true,
        consultants: { include: { consultant: true } },
      },
    });
    return this.generateOneAssessmentReport(tp, session);
  }

  private async generateOne(trainingParticipant: any, session: any) {
    const cert = await this.prisma.certificate.upsert({
      where: { trainingParticipantId: trainingParticipant.id },
      create: { trainingParticipantId: trainingParticipant.id, pdfUrl: '' },
      update: { generatedAt: new Date() },
    });

    const result = this.resolveResult(trainingParticipant);
    const sessionDate = session.date ? formatLongDate(new Date(session.date)) : null;
    // Participante SOMENTE_TEORICA não fez a prática: o certificado mostra só
    // as horas teóricas do curso.
    const cargaHoraria = this.formatCargaHoraria(
      session.course.theoryHours,
      trainingParticipant.participationType === 'SOMENTE_TEORICA' ? 0 : session.course.practiceHours,
    );

    const consultant = session.responsibleConsultant;
    const signatureUrl = await this.resolveConsultantSignatureUrl(consultant);

    // Assinatura do participante: mesmo padrão (bucket privado, signed URL de 300s).
    // Sem signaturePath não chama o storage; falha na signed URL segue sem assinatura.
    // O signaturePath não vai ao template — só a signed URL resolvida.
    const { signaturePath, ...participantData } = trainingParticipant.participant;
    let participantSignatureUrl: string | null = null;
    if (signaturePath) {
      participantSignatureUrl = await this.storage
        .getSignedUrl(SIGNATURE_BUCKET, signaturePath, 300)
        .catch(() => null);
    }

    // Garante que contentItems é um array (campo Json? pode vir como null)
    const contentItems = Array.isArray(session.course.contentItems)
      ? session.course.contentItems
      : null;

    const pdf = await this.pdfGenerator.renderCertificate({
      participant: {
        ...participantData,
        cpf: this.formatCpf(participantData.cpf),
        signatureUrl: participantSignatureUrl,
      },
      session: { ...session, date: sessionDate },
      company: session.company,
      course: { ...session.course, contentItems },
      consultant: { ...consultant, signatureUrl },
      result,
      certificateId: cert.id,
      cargaHoraria,
    });

    // Timestamp no path para bustar o cache do CDN do Supabase
    const fileName = `${session.id}/${trainingParticipant.participantId}-${Date.now()}.pdf`;
    const url = await this.storage.upload('certificates', fileName, pdf, 'application/pdf');

    const updated = await this.prisma.certificate.update({
      where: { id: cert.id },
      data: { pdfUrl: url },
    });

    // O anterior só é apagado depois que o banco aponta para o novo: uma
    // interrupção no meio nunca deixa o registro apontando para arquivo apagado.
    const oldPath = cert.pdfUrl ? cert.pdfUrl.split('/certificates/')[1] : null;
    if (oldPath) await this.storage.delete('certificates', oldPath).catch(() => null);

    return updated;
  }

  /**
   * Bucket 'signatures' é privado: resolve o path para uma signed URL temporária
   * (5 min bastam para o Puppeteer renderizar). Cadastro antigo pode ter a URL
   * completa. Sem assinatura ou com falha no Storage, o PDF sai sem a imagem.
   */
  private async resolveConsultantSignatureUrl(
    consultant: { signatureUrl?: string | null } | null | undefined,
  ): Promise<string | null> {
    if (!consultant?.signatureUrl) return null;
    const sigPath = consultant.signatureUrl.startsWith('http')
      ? consultant.signatureUrl.replace(/.*\/signatures\//, '')
      : consultant.signatureUrl;
    return this.storage.getSignedUrl('signatures', sigPath, 300).catch(() => null);
  }

  /** Cor da barra de progresso por tópico — mesmos limiares usados no preview do app web */
  private categoryBarColor(percent: number): string {
    if (percent > 75) return '#48bb78';
    if (percent > 50) return '#ecc94b';
    return '#fc8181';
  }

  /** 12345678900 → 123.456.789-00 (valor fora do padrão de 11 dígitos segue como veio). */
  private formatCpf(cpf: string | null | undefined): string | null {
    if (!cpf) return null;
    const digits = cpf.replace(/\D/g, '');
    if (digits.length !== 11) return cpf;
    return digits.replace(/(\d{3})(\d{3})(\d{3})(\d{2})/, '$1.$2.$3-$4');
  }

  private formatCargaHoraria(theoryHours: number, practiceHours: number): string {
    const total = theoryHours + practiceHours;
    if (practiceHours > 0) {
      const practiceStr = Number.isInteger(practiceHours)
        ? `${practiceHours}h00`
        : `${practiceHours}h`;
      return `${total} horas (${theoryHours} horas teóricas e ${practiceStr} horas práticas)`;
    }
    return `${total} horas teóricas`;
  }

  private resolveResult(trainingParticipant: any): string | null {
    if (trainingParticipant.participationType === 'SOMENTE_TEORICA') return null;
    if (trainingParticipant.status === 'APROVADO') return 'Aprovado';
    return null;
  }

  async generateAssessmentReports(trainingSessionId: string) {
    const session = await this.prisma.trainingSession.findUniqueOrThrow({
      where: { id: trainingSessionId },
      include: {
        company: true,
        course: true,
        consultants: { include: { consultant: true } },
        participants: {
          include: {
            participant: true,
            assessment: {
              include: {
                consultant: true,
                items: {
                  include: {
                    infractionNote: {
                      include: { infraction: { include: { category: true } } },
                    },
                  },
                },
              },
            },
          },
        },
      },
    });

    const withAssessment = session.participants.filter((tp) => tp.assessment !== null);

    const results = await Promise.allSettled(
      withAssessment.map((tp) => this.generateOneAssessmentReport(tp, session)),
    );

    return results.map((r, i) => ({
      participantId: withAssessment[i].participantId,
      status: r.status,
      error: r.status === 'rejected' ? (r.reason as Error).message : undefined,
    }));
  }

  private async generateOneAssessmentReport(trainingParticipant: any, session: any) {
    const assessment = trainingParticipant.assessment;
    const participant = trainingParticipant.participant;

    // Quem assina é quem avaliou, nunca o responsável do treinamento. Consultor
    // excluído deixa a avaliação sem avaliador: o relatório sai só com cidade e
    // data. Só estes campos vão ao template (sem e-mail, telefone ou path).
    const evaluator = assessment.consultant;
    const consultant = evaluator
      ? {
          name: evaluator.name,
          credentialDetran: evaluator.credentialDetran,
          regMte: evaluator.regMte,
          signatureUrl: await this.resolveConsultantSignatureUrl(evaluator),
        }
      : null;

    // Busca os tópicos do curso (mesmo os não avaliados nesta sessão, que contam 100%) —
    // necessário para o bloco "Resultado da Avaliação" (mostra todos os tópicos do curso) e
    // para manter a ordem canônica (CV, RR, CS, TP) nas seções da página 1.
    const courseCategories = await findCourseCategories(this.prisma, session.courseId);

    const { topicSections, categoryScores, overallScorePercent, resultLabel, resultBadgeClass } =
      this.buildScoreData(assessment.items, courseCategories);

    const conclusionParagraphs = await this.getConclusionParagraphs(overallScorePercent);

    // Fusos: ver report-dates.util.ts (data em UTC, horário em Brasília).
    const assessmentDate = assessment.date ? formatCalendarDate(new Date(assessment.date)) : null;
    const startTime = assessment.startTime ? formatClock(new Date(assessment.startTime)) : null;
    const endTime = assessment.endTime ? formatClock(new Date(assessment.endTime)) : null;
    const footerMonth = assessment.date ? formatMonthYear(new Date(assessment.date)) : null;
    const signatureDate = assessment.date ? formatLongDate(new Date(assessment.date)) : null;
    const cnhExpiration = participant.cnhExpiration
      ? formatCalendarDate(new Date(participant.cnhExpiration))
      : null;

    const pdf = await this.pdfGenerator.renderAssessmentReport({
      participantName: participant.name,
      firstName: participant.name.split(' ')[0],
      cnhCategory: participant.cnhCategory ?? '—',
      cnhExpiration: cnhExpiration ?? '—',
      location: `${session.city}/${session.state}`,
      assessmentDate,
      startTime,
      endTime,
      footerMonth,
      signatureDate,
      topicSections,
      categoryScores,
      overallScorePercent,
      resultLabel,
      resultBadgeClass,
      conclusionParagraphs,
      consultantCity: session.city,
      consultant,
    });

    const fileName = `${session.id}/${trainingParticipant.participantId}-relatorio-${Date.now()}.pdf`;
    const url = await this.storage.upload('reports', fileName, pdf, 'application/pdf');

    const updated = await this.prisma.practicalAssessment.update({
      where: { id: assessment.id },
      data: { reportPdfUrl: url, reportGeneratedAt: new Date() },
    });

    // Mesmo cuidado do certificado: apaga o anterior só depois de gravar o novo.
    const oldPath = assessment.reportPdfUrl ? assessment.reportPdfUrl.split('/reports/')[1] : null;
    if (oldPath) await this.storage.delete('reports', oldPath).catch(() => null);

    return updated;
  }

  /**
   * A partir dos itens marcados na avaliação e da lista completa de categorias, monta:
   *  - `topicSections`: só os tópicos com ao menos uma infração marcada (página 1), na
   *    ordem canônica das categorias, com o texto fixo do tópico (`category.description`,
   *    quando cadastrado — CV e TP ainda não têm) e as infrações ordenadas por `infraction.order`.
   *  - `categoryScores` / `overallScorePercent` / `resultLabel` / `resultBadgeClass`: o bloco
   *    "Resultado da Avaliação" da página 2, com todos os tópicos do curso — mesma fórmula usada
   *    em PracticalAssessmentsService.applyScore() e no preview do app web (score bruto para
   *    a média geral e para o limiar de cor da barra; arredondado só para exibição).
   */
  private buildScoreData(items: any[], allCategories: any[]) {
    const byCategoryDeductions = new Map<string, number[]>();
    const byCategoryInfractions = new Map<string, Array<{ order: number; title: string; body: string | null; observation: string | null }>>();

    for (const item of items) {
      const note = item.infractionNote;
      const infraction = note?.infraction;
      const category = infraction?.category;
      if (!category) continue;

      if (!byCategoryDeductions.has(category.id)) byCategoryDeductions.set(category.id, []);
      byCategoryDeductions.get(category.id)!.push(note.deduction);

      if (!byCategoryInfractions.has(category.id)) byCategoryInfractions.set(category.id, []);
      byCategoryInfractions.get(category.id)!.push({
        order: infraction.order,
        title: infraction.description,
        body: note.comment ?? null,
        observation: item.observation ?? null,
      });
    }

    const rawScores = allCategories.map((cat) =>
      calculateCategoryScore(byCategoryDeductions.get(cat.id) ?? [], cat._count.infractions),
    );

    const categoryScores = allCategories.map((cat, i) => ({
      code: cat.code,
      name: cat.name,
      percent: Math.round(rawScores[i]),
      barColor: this.categoryBarColor(rawScores[i]),
    }));

    const overallScore = calculateOverallScore(rawScores);
    const overallScorePercent = Math.round(overallScore);
    const resultLabel = getApprovalLabel(overallScore);
    const resultBadgeClass = overallScore >= 70 ? '' : 'reprovado';

    const topicSections = allCategories
      .filter((cat) => byCategoryInfractions.has(cat.id))
      .map((cat) => ({
        code: cat.code,
        name: cat.name,
        description: cat.description ?? null,
        infractions: byCategoryInfractions
          .get(cat.id)!
          .sort((a, b) => a.order - b.order)
          .map(({ title, body, observation }) => ({ title, body, observation })),
      }));

    return { topicSections, categoryScores, overallScorePercent, resultLabel, resultBadgeClass };
  }

  /**
   * Texto de fechamento (carta) da página 2, que varia conforme a faixa de percentual geral
   * atingida (`overallScorePercent`) — não por tópico. Busca em `ReportConclusionText` a faixa
   * cujo [minPercent, maxPercent] contém o percentual e devolve o texto já separado em
   * parágrafos (o campo `text` guarda os parágrafos concatenados com '\n\n').
   *
   * Fallback: as 3 faixas cadastradas via seed cobrem 0–100 sem lacunas, então isso só deve
   * acontecer se o seed ainda não rodou no ambiente. Nesse caso, devolve um parágrafo de aviso
   * claramente identificável (em vez de silenciosamente usar o texto de outra faixa), para que
   * o problema seja percebido na revisão do PDF em vez de passar despercebido.
   */
  private async getConclusionParagraphs(overallScorePercent: number): Promise<string[]> {
    const match = await this.prisma.reportConclusionText.findFirst({
      where: {
        minPercent: { lte: overallScorePercent },
        maxPercent: { gte: overallScorePercent },
      },
    });

    if (!match) {
      return [
        'Texto de conclusão não configurado para esta faixa de pontuação (ReportConclusionText). ' +
          'Verifique se o seed foi executado neste ambiente.',
      ];
    }

    return match.text.split('\n\n');
  }

  async findAssessmentReportsByTrainingSession(trainingSessionId: string) {
    const participants = await this.prisma.trainingParticipant.findMany({
      where: { trainingSessionId },
      include: {
        participant: { select: { id: true, name: true } },
        assessment: {
          select: { id: true, reportPdfUrl: true, reportGeneratedAt: true },
        },
      },
      orderBy: { participant: { name: 'asc' } },
    });

    return participants.map((tp) => ({
      participantId: tp.participantId,
      participantName: tp.participant.name,
      status: tp.status,
      assessmentReport: tp.assessment?.reportPdfUrl
        ? {
            id: tp.assessment.id,
            pdfUrl: tp.assessment.reportPdfUrl,
            generatedAt: tp.assessment.reportGeneratedAt,
          }
        : null,
    }));
  }

  async getAssessmentReportDownloadUrl(assessmentId: string, user: JwtPayload): Promise<{ url: string }> {
    const assessment = await this.prisma.practicalAssessment.findUnique({
      where: { id: assessmentId },
      include: {
        trainingParticipant: {
          include: {
            participant: { select: { name: true } },
            training: {
              include: {
                consultants: true,
              },
            },
          },
        },
      },
    });

    if (!assessment || !assessment.reportPdfUrl) {
      throw new NotFoundException('Relatório não encontrado ou ainda não gerado');
    }

    const session = assessment.trainingParticipant.training;

    if (user.role === 'CLIENT') {
      if (session.companyId !== user.companyId) {
        throw new ForbiddenException('Acesso negado');
      }
    } else if (user.role === 'CONSULTANT') {
      const isAssigned =
        session.responsibleConsultantId === user.consultantId ||
        session.consultants.some((c: any) => c.consultantId === user.consultantId);
      if (!isAssigned) {
        throw new ForbiddenException('Você não tem acesso a este relatório');
      }
    }

    const pdfPath = assessment.reportPdfUrl.split('/reports/')[1];
    const baseName = sanitizeName(assessment.trainingParticipant.participant.name, 'participante');
    const url = await this.storage.getSignedUrl('reports', pdfPath, 300, documentFileName(baseName, 'relatorio'));
    return { url };
  }

  async findByTrainingSession(trainingSessionId: string, user: JwtPayload) {
    if (user.role === 'CLIENT') {
      const session = await this.prisma.trainingSession.findUnique({
        where: { id: trainingSessionId },
        select: { companyId: true },
      });
      if (!session) throw new NotFoundException('Sessão não encontrada');
      if (session.companyId !== user.companyId) throw new ForbiddenException('Acesso negado');
    }

    const participants = await this.prisma.trainingParticipant.findMany({
      where: { trainingSessionId },
      include: {
        participant: { select: { id: true, name: true } },
        certificate: true,
      },
      orderBy: { participant: { name: 'asc' } },
    });

    return participants.map((tp) => ({
      participantId: tp.participantId,
      participantName: tp.participant.name,
      status: tp.status,
      // Registro sem pdfUrl é um certificado cuja geração não terminou: pendente.
      certificate: tp.certificate?.pdfUrl
        ? {
            id: tp.certificate.id,
            pdfUrl: tp.certificate.pdfUrl,
            generatedAt: tp.certificate.generatedAt,
            sentToParticipant: tp.certificate.sentToParticipant,
            sentToCompany: tp.certificate.sentToCompany,
          }
        : null,
    }));
  }

  async findById(id: string) {
    const cert = await this.prisma.certificate.findUnique({
      where: { id },
      include: {
        trainingParticipant: {
          include: { participant: true, training: { include: { company: true, course: true } } },
        },
      },
    });
    if (!cert) throw new NotFoundException('Certificado não encontrado');
    return {
      ...cert,
      trainingParticipant: withPublicParticipant(cert.trainingParticipant),
    };
  }

  async getDownloadUrl(id: string, user: JwtPayload): Promise<{ url: string }> {
    const cert = await this.prisma.certificate.findUnique({
      where: { id },
      include: {
        trainingParticipant: {
          include: { participant: { select: { name: true } }, training: { select: { companyId: true } } },
        },
      },
    });
    if (!cert || !cert.pdfUrl) throw new NotFoundException('Certificado não encontrado ou ainda não gerado');

    if (user.role === 'CLIENT') {
      if (cert.trainingParticipant.training.companyId !== user.companyId) {
        throw new ForbiddenException('Acesso negado');
      }
    }

    const pdfPath = cert.pdfUrl.split('/certificates/')[1];
    const baseName = sanitizeName(cert.trainingParticipant.participant.name, 'participante');
    const url = await this.storage.getSignedUrl('certificates', pdfPath, 300, documentFileName(baseName, 'certificado'));
    return { url };
  }

  async sendByEmail(certificateId: string, to: 'participant' | 'company' | 'both') {
    const cert = await this.prisma.certificate.findUniqueOrThrow({
      where: { id: certificateId },
      include: {
        trainingParticipant: {
          include: {
            participant: true,
            assessment: { select: { reportPdfUrl: true } },
            training: { include: { company: { include: { contacts: true } }, course: true } },
          },
        },
      },
    });

    const pdfPath = cert.pdfUrl!.split('/certificates/')[1];
    const pdfBuffer = await this.storage.download('certificates', pdfPath);
    const tp = cert.trainingParticipant;
    const companyLogoUrl = tp.training.company.logoUrl;
    const courseName = tp.training.course.name;

    // Se o participante já tem relatório de avaliação técnica gerado, anexa
    // junto no mesmo e-mail do certificado.
    let reportPdfBuffer: Buffer | null = null;
    if (tp.assessment?.reportPdfUrl) {
      const reportPath = tp.assessment.reportPdfUrl.split('/reports/')[1];
      if (reportPath) {
        reportPdfBuffer = await this.storage.download('reports', reportPath).catch(() => null);
      }
    }

    if ((to === 'participant' || to === 'both') && tp.participant.email) {
      await this.email.sendCertificateAndReport(
        tp.participant.email,
        tp.participant.name,
        courseName,
        pdfBuffer,
        companyLogoUrl,
        reportPdfBuffer,
      );
      await this.prisma.certificate.update({
        where: { id: certificateId },
        data: { sentToParticipant: true },
      });
    }

    if (to === 'company' || to === 'both') {
      const primary = tp.training.company.contacts.find((c: any) => c.isPrimary);
      if (primary) {
        await this.email.sendCertificateAndReport(
          primary.email,
          tp.participant.name,
          courseName,
          pdfBuffer,
          companyLogoUrl,
          reportPdfBuffer,
        );
        await this.prisma.certificate.update({
          where: { id: certificateId },
          data: { sentToCompany: true },
        });
      }
    }
  }
}
