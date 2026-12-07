import { Test, TestingModule } from '@nestjs/testing';
import { CertificatesService } from 'src/certificates/certificates.service';
import { PdfGeneratorService } from 'src/certificates/pdf-generator.service';
import { PrismaService } from 'src/prisma/prisma.service';
import { StorageService } from 'src/storage/storage.service';
import { EmailService } from 'src/email/email.service';
import * as fs from 'fs';
import * as path from 'path';
import Handlebars from 'handlebars';

const mockStorage = { upload: jest.fn(), delete: jest.fn(), getSignedUrl: jest.fn(), download: jest.fn() };
const mockPdfGenerator = { renderCertificate: jest.fn(), renderAssessmentReport: jest.fn() };

const mockPrisma = {
  trainingParticipant: { findUniqueOrThrow: jest.fn(), findMany: jest.fn() },
  trainingSession: { findUniqueOrThrow: jest.fn() },
  certificate: { upsert: jest.fn(), update: jest.fn(), findUnique: jest.fn() },
  practicalAssessment: { update: jest.fn(), findUnique: jest.fn() },
  reportConclusionText: { findFirst: jest.fn() },
  assessmentCategory: { findMany: jest.fn() },
};

const PARTICIPANT_SIGNATURE_PATH = 'participants/p1/1730000000000.png';
const CONSULTANT_SIGNATURE_PATH = 'consultants/c1/1729000000000.png';

function buildTrainingParticipant(overrides: Record<string, unknown> = {}) {
  return {
    id: 'tp1',
    participantId: 'p1',
    trainingSessionId: 's1',
    status: 'APROVADO',
    participationType: 'PRESENCIAL',
    assessment: null,
    participant: {
      id: 'p1',
      name: 'Maria da Silva',
      signaturePath: PARTICIPANT_SIGNATURE_PATH,
    },
    ...overrides,
  };
}

function buildSession(consultantSignatureUrl: string | null = null) {
  return {
    id: 's1',
    date: new Date('2026-10-01T12:00:00Z'),
    company: { id: 'c1', name: 'Empresa' },
    course: { name: 'Curso', theoryHours: 4, practiceHours: 2, contentItems: [] },
    responsibleConsultant: {
      id: 'cons1',
      name: 'Consultor',
      signatureUrl: consultantSignatureUrl,
      credentialDetran: null,
      regMte: null,
    },
  };
}

describe('CertificatesService', () => {
  let service: CertificatesService;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      providers: [
        CertificatesService,
        { provide: PrismaService, useValue: mockPrisma },
        { provide: PdfGeneratorService, useValue: mockPdfGenerator },
        { provide: StorageService, useValue: mockStorage },
        { provide: EmailService, useValue: {} },
      ],
    }).compile();

    service = module.get<CertificatesService>(CertificatesService);
    jest.clearAllMocks();
    mockPrisma.certificate.upsert.mockResolvedValue({ id: 'cert1', pdfUrl: '' });
    mockPrisma.certificate.update.mockResolvedValue({ id: 'cert1', pdfUrl: 'https://storage/certificates/x.pdf' });
    mockPdfGenerator.renderCertificate.mockResolvedValue(Buffer.from('pdf'));
    mockStorage.upload.mockResolvedValue('https://storage/certificates/s1/p1-1.pdf');
    mockStorage.getSignedUrl.mockImplementation(async (_bucket: string, path: string) => `https://signed/${path}`);
  });

  describe('formatCargaHoraria: texto da carga horaria no certificado', () => {
    const format = (theory: number, practice: number): string =>
      (service as any).formatCargaHoraria(theory, practice);

    it('teoria + pratica: "horas praticas" no plural', () => {
      expect(format(4, 2)).toBe('6 horas (4 horas teóricas e 2h00 horas práticas)');
    });

    it('so teoria: mostra so as horas teoricas', () => {
      expect(format(4, 0)).toBe('4 horas teóricas');
    });
  });

  describe('generateCertificateForParticipant (assinatura do participante)', () => {
    it('resolve a signed URL (300s, bucket signatures) da assinatura do participante e passa ao renderer', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());

      await service.generateCertificateForParticipant('tp1');

      expect(mockStorage.getSignedUrl).toHaveBeenCalledTimes(1);
      expect(mockStorage.getSignedUrl).toHaveBeenCalledWith('signatures', PARTICIPANT_SIGNATURE_PATH, 300);
      expect(mockPdfGenerator.renderCertificate).toHaveBeenCalledTimes(1);
      const data = mockPdfGenerator.renderCertificate.mock.calls[0][0];
      expect(data.participant.signatureUrl).toBe(`https://signed/${PARTICIPANT_SIGNATURE_PATH}`);
      expect(data.participant.name).toBe('Maria da Silva');
    });

    it('segue com signatureUrl null se getSignedUrl do participante falhar, e o PDF ainda sai', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());
      mockStorage.getSignedUrl.mockRejectedValue(new Error('storage offline'));

      await expect(service.generateCertificateForParticipant('tp1')).resolves.toBeDefined();

      expect(mockPdfGenerator.renderCertificate).toHaveBeenCalledTimes(1);
      const data = mockPdfGenerator.renderCertificate.mock.calls[0][0];
      expect(data.participant.signatureUrl).toBeNull();
      expect(mockStorage.upload).toHaveBeenCalledTimes(1);
    });

    it('sem signaturePath não chama o storage para o aluno e signatureUrl é null', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(
        buildTrainingParticipant({
          participant: { id: 'p1', name: 'Maria da Silva', signaturePath: null },
        }),
      );
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());

      await service.generateCertificateForParticipant('tp1');

      expect(mockStorage.getSignedUrl).not.toHaveBeenCalled();
      const data = mockPdfGenerator.renderCertificate.mock.calls[0][0];
      expect(data.participant.signatureUrl).toBeNull();
    });

    it('sem signaturePath, a assinatura do consultor continua sendo resolvida separadamente', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(
        buildTrainingParticipant({
          participant: { id: 'p1', name: 'Maria da Silva', signaturePath: null },
        }),
      );
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(
        buildSession(`https://x.supabase.co/storage/v1/object/signatures/${CONSULTANT_SIGNATURE_PATH}`),
      );

      await service.generateCertificateForParticipant('tp1');

      expect(mockStorage.getSignedUrl).toHaveBeenCalledTimes(1);
      expect(mockStorage.getSignedUrl).toHaveBeenCalledWith('signatures', CONSULTANT_SIGNATURE_PATH, 300);
      const data = mockPdfGenerator.renderCertificate.mock.calls[0][0];
      expect(data.participant.signatureUrl).toBeNull();
      expect(data.consultant.signatureUrl).toBe(`https://signed/${CONSULTANT_SIGNATURE_PATH}`);
    });

    it('não repassa signaturePath ao renderer (só signatureUrl)', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());

      await service.generateCertificateForParticipant('tp1');

      const data = mockPdfGenerator.renderCertificate.mock.calls[0][0];
      expect(data.participant).not.toHaveProperty('signaturePath');
      expect(JSON.stringify(data)).not.toContain('"signaturePath"');
    });
  });

  describe('troca do PDF ao gerar de novo', () => {
    const order = (fn: jest.Mock) => fn.mock.invocationCallOrder[0];

    function setupReport(reportPdfUrl: string | null) {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(
        buildTrainingParticipant({ assessment: { id: 'a1', reportPdfUrl, items: [] } }),
      );
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue({
        ...buildSession(),
        courseId: 'course1',
        city: 'Campinas',
        state: 'SP',
        consultants: [],
      });
      mockPrisma.assessmentCategory.findMany.mockResolvedValue([]);
      mockPrisma.reportConclusionText.findFirst.mockResolvedValue({ text: 'x' });
      mockPdfGenerator.renderAssessmentReport.mockResolvedValue(Buffer.from('pdf'));
      mockPrisma.practicalAssessment.update.mockResolvedValue({ id: 'a1' });
    }

    it('certificado: sobe o novo e grava no banco antes de apagar o antigo', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());
      mockPrisma.certificate.upsert.mockResolvedValue({ id: 'cert1', pdfUrl: 'https://storage/certificates/s1/old.pdf' });
      mockStorage.delete.mockResolvedValue(undefined);

      await service.generateCertificateForParticipant('tp1');

      expect(mockStorage.delete).toHaveBeenCalledWith('certificates', 's1/old.pdf');
      expect(order(mockStorage.upload)).toBeLessThan(order(mockPrisma.certificate.update));
      expect(order(mockPrisma.certificate.update)).toBeLessThan(order(mockStorage.delete));
    });

    it('certificado: sem PDF anterior não apaga nada', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());

      await service.generateCertificateForParticipant('tp1');

      expect(mockStorage.delete).not.toHaveBeenCalled();
    });

    it('certificado: se o upload falhar, o antigo fica', async () => {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(buildTrainingParticipant());
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue(buildSession());
      mockPrisma.certificate.upsert.mockResolvedValue({ id: 'cert1', pdfUrl: 'https://storage/certificates/s1/old.pdf' });
      mockStorage.upload.mockRejectedValue(new Error('storage offline'));

      await expect(service.generateCertificateForParticipant('tp1')).rejects.toThrow('storage offline');

      expect(mockStorage.delete).not.toHaveBeenCalled();
      expect(mockPrisma.certificate.update).not.toHaveBeenCalled();
    });

    it('relatório: sobe o novo e grava no banco antes de apagar o antigo', async () => {
      setupReport('https://storage/reports/s1/old.pdf');
      mockStorage.upload.mockResolvedValue('https://storage/reports/s1/new.pdf');
      mockStorage.delete.mockResolvedValue(undefined);

      await service.generateReportForParticipant('tp1');

      expect(mockStorage.delete).toHaveBeenCalledWith('reports', 's1/old.pdf');
      expect(order(mockStorage.upload)).toBeLessThan(order(mockPrisma.practicalAssessment.update));
      expect(order(mockPrisma.practicalAssessment.update)).toBeLessThan(order(mockStorage.delete));
    });

    it('relatório: se o upload falhar, o antigo fica', async () => {
      setupReport('https://storage/reports/s1/old.pdf');
      mockStorage.upload.mockRejectedValue(new Error('storage offline'));

      await expect(service.generateReportForParticipant('tp1')).rejects.toThrow('storage offline');

      expect(mockStorage.delete).not.toHaveBeenCalled();
      expect(mockPrisma.practicalAssessment.update).not.toHaveBeenCalled();
    });
  });

  describe('findByTrainingSession: certificado sem arquivo', () => {
    it('certificado sem pdfUrl volta como null', async () => {
      mockPrisma.trainingParticipant.findMany.mockResolvedValue([
        { participantId: 'p1', participant: { id: 'p1', name: 'A' }, status: 'APROVADO', certificate: { id: 'c1', pdfUrl: '' } },
        {
          participantId: 'p2',
          participant: { id: 'p2', name: 'B' },
          status: 'APROVADO',
          certificate: { id: 'c2', pdfUrl: 'https://x/certificates/a.pdf' },
        },
      ]);

      const rows = await service.findByTrainingSession('s1', { sub: 'u1', role: 'ADMIN' } as any);

      expect(rows[0].certificate).toBeNull();
      expect(rows[1].certificate?.id).toBe('c2');
    });
  });

  describe('findById: assinatura do participante', () => {
    it('não expõe signaturePath/signatureUpdatedAt e devolve hasSignature', async () => {
      mockPrisma.certificate.findUnique.mockResolvedValue({
        id: 'cert1',
        trainingParticipant: {
          id: 'tp1',
          training: { id: 's1' },
          participant: { id: 'p1', name: 'Maria', signaturePath: PARTICIPANT_SIGNATURE_PATH, signatureUpdatedAt: new Date() },
        },
      });
      const result = (await service.findById('cert1')) as any;
      const p = result.trainingParticipant.participant;
      expect(p.hasSignature).toBe(true);
      expect(p).not.toHaveProperty('signaturePath');
      expect(p).not.toHaveProperty('signatureUpdatedAt');
      expect(result.trainingParticipant.training).toEqual({ id: 's1' });
    });
  });

  describe('buildScoreData: observacao do instrutor', () => {
    const cat = { id: 'cat1', code: 'CV', name: 'Cat', description: null, _count: { infractions: 5 } };
    const item = (order: number, desc: string, observation?: string | null) => ({
      ...(observation !== undefined ? { observation } : {}),
      infractionNote: {
        deduction: 1,
        comment: 'c',
        infraction: { order, description: desc, category: { id: 'cat1' } },
      },
    });
    const build = (items: any[]) => (service as any).buildScoreData(items, [cat]);

    it('repassa a observacao da infracao', () => {
      const data = build([item(1, 'A', 'texto')]);
      expect(data.topicSections[0].infractions[0].observation).toBe('texto');
    });

    it('sem observacao fica null', () => {
      const data = build([item(1, 'A'), item(2, 'B', null)]);
      expect(data.topicSections[0].infractions.map((i: any) => i.observation)).toEqual([null, null]);
    });

    it('continua ordenando por order', () => {
      const data = build([item(2, 'B', 'y'), item(1, 'A', 'x')]);
      expect(data.topicSections[0].infractions.map((i: any) => i.title)).toEqual(['A', 'B']);
    });
  });

  describe('template assessment-report: observacao do instrutor', () => {
    const tpl = Handlebars.compile(
      fs.readFileSync(path.join(__dirname, '..', 'src', 'certificates', 'templates', 'assessment-report.html'), 'utf-8'),
    );
    const render = (observation: string | null) =>
      tpl({
        topicSections: [
          { code: 'CV', name: 'Cat', description: null, infractions: [{ title: 'A', body: 'b', observation }] },
        ],
        categoryScores: [],
        conclusionParagraphs: [],
      });

    it('escapa HTML da observacao', () => {
      const html = render('a <b>x</b> & "q"' + String.fromCharCode(10) + 'linha2');
      expect(html).toContain('<div class="instructor-note"><span class="instructor-note-label">Observação do instrutor:</span>');
      expect(html).toContain('&lt;b&gt;');
      expect(html).toContain('&amp;');
      expect(html).toContain('&quot;');
      expect(html).not.toContain('<b>x</b>');
    });

    it('preserva a quebra do texto e nao deixa whitespace entre a div e o rotulo', () => {
      const html = render('linha1' + String.fromCharCode(10) + 'linha2');
      expect(html).toContain('linha1' + String.fromCharCode(10) + 'linha2');
      expect(html).not.toMatch(/<div class="instructor-note">\s/);
    });

    it('nao renderiza o bloco sem observacao', () => {
      expect(render(null)).not.toContain('<div class="instructor-note">');
    });
  });

  describe('relatório: consultor que avaliou', () => {
    const evaluator = {
      id: 'cons2',
      name: 'Avaliador',
      signatureUrl: CONSULTANT_SIGNATURE_PATH,
      credentialDetran: '123',
      regMte: 'MTE 456',
      email: 'a@x.com',
      phone: '11999999999',
    };

    function setup(consultant: Record<string, unknown> | null) {
      mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(
        buildTrainingParticipant({ assessment: { id: 'a1', reportPdfUrl: null, items: [], consultant } }),
      );
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue({
        ...buildSession('consultants/responsavel/1.png'),
        courseId: 'course1',
        city: 'Campinas',
        state: 'SP',
      });
      mockPrisma.assessmentCategory.findMany.mockResolvedValue([]);
      mockPrisma.reportConclusionText.findFirst.mockResolvedValue({ text: 'x' });
      mockPdfGenerator.renderAssessmentReport.mockResolvedValue(Buffer.from('pdf'));
    }

    const rendered = () => mockPdfGenerator.renderAssessmentReport.mock.calls[0][0];

    it('usa o avaliador, e não o responsável do treinamento', async () => {
      setup(evaluator);
      await service.generateReportForParticipant('tp1');
      expect(rendered().consultant).toEqual({
        name: 'Avaliador',
        credentialDetran: '123',
        regMte: 'MTE 456',
        signatureUrl: `https://signed/${CONSULTANT_SIGNATURE_PATH}`,
      });
      expect(mockStorage.getSignedUrl).toHaveBeenCalledWith('signatures', CONSULTANT_SIGNATURE_PATH, 300);
      const include = mockPrisma.trainingParticipant.findUniqueOrThrow.mock.calls[0][0].include;
      expect(include.assessment.include.consultant).toBe(true);
    });

    it('assinatura gravada como URL completa também resolve', async () => {
      setup({ ...evaluator, signatureUrl: `https://x/storage/v1/object/signatures/${CONSULTANT_SIGNATURE_PATH}` });
      await service.generateReportForParticipant('tp1');
      expect(rendered().consultant.signatureUrl).toBe(`https://signed/${CONSULTANT_SIGNATURE_PATH}`);
    });

    it('falha no storage: o PDF sai sem a imagem', async () => {
      setup(evaluator);
      mockStorage.getSignedUrl.mockRejectedValue(new Error('storage offline'));
      await service.generateReportForParticipant('tp1');
      expect(rendered().consultant.signatureUrl).toBeNull();
    });

    it('avaliador excluído: consultant null, sem cair no responsável', async () => {
      setup(null);
      await service.generateReportForParticipant('tp1');
      expect(rendered().consultant).toBeNull();
      expect(mockStorage.getSignedUrl).not.toHaveBeenCalled();
    });

    it('geração da sessão inteira também carrega o avaliador', async () => {
      mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue({ ...buildSession(), participants: [] });
      await service.generateAssessmentReports('s1');
      const include = mockPrisma.trainingSession.findUniqueOrThrow.mock.calls[0][0].include;
      expect(include.participants.include.assessment.include.consultant).toBe(true);
    });
  });

  describe('template assessment-report: assinatura', () => {
    const tpl = Handlebars.compile(
      fs.readFileSync(path.join(__dirname, '..', 'src', 'certificates', 'templates', 'assessment-report.html'), 'utf-8'),
    );
    const render = (consultant: Record<string, unknown> | null) =>
      tpl({ consultantCity: 'Campinas', signatureDate: '5 de dezembro de 2026', consultant });
    // O CSS do template também cita as classes: as buscas são pela marcação.
    const full = { name: 'Ana', credentialDetran: '123', regMte: 'MTE 456', signatureUrl: 'https://signed/a.png' };

    it('mostra imagem, linha, nome, credencial e registro', () => {
      const html = render(full);
      expect(html).toContain('<img class="signer-img" src="https://signed/a.png"');
      expect(html).toContain('<div class="signer-line"></div>');
      expect(html).toContain('Ana');
      expect(html).toContain('Credencial Detran-SP 123');
      expect(html).toContain('MTE 456');
    });

    it('sem assinatura, credencial e registro: só a linha e o nome', () => {
      const html = render({ name: 'Ana', credentialDetran: null, regMte: null, signatureUrl: null });
      expect(html).not.toContain('<img class="signer-img"');
      expect(html).toContain('<div class="signer-line"></div>');
      expect(html).not.toContain('Credencial Detran-SP');
    });

    it('sem consultor: só cidade e data', () => {
      const html = render(null);
      expect(html).toContain('Campinas, 5 de dezembro de 2026');
      expect(html).not.toContain('<div class="signer">');
      expect(html).not.toContain('<div class="signer-line">');
    });

    it('escapa o nome', () => {
      expect(render({ ...full, name: 'A <b>&' })).toContain('A &lt;b&gt;&amp;');
    });
  });

  describe('download individual', () => {
    const admin = { sub: 'u1', role: 'ADMIN' } as any;
    const participant = { name: 'João da Silva' };

    it('assina o certificado com o nome da pessoa no arquivo', async () => {
      mockPrisma.certificate.findUnique.mockResolvedValue({
        pdfUrl: 'https://x/certificates/s1/a.pdf',
        trainingParticipant: { participant, training: { companyId: 'c1' } },
      });

      await service.getDownloadUrl('cert1', admin);

      expect(mockStorage.getSignedUrl).toHaveBeenCalledWith(
        'certificates', 's1/a.pdf', 300, 'Joao_da_Silva-certificado.pdf',
      );
    });

    it('assina o relatório com o nome da pessoa no arquivo', async () => {
      mockPrisma.practicalAssessment.findUnique.mockResolvedValue({
        reportPdfUrl: 'https://x/reports/s1/r.pdf',
        trainingParticipant: { participant, training: { companyId: 'c1', consultants: [] } },
      });

      await service.getAssessmentReportDownloadUrl('a1', admin);

      expect(mockStorage.getSignedUrl).toHaveBeenCalledWith(
        'reports', 's1/r.pdf', 300, 'Joao_da_Silva-relatorio.pdf',
      );
    });
  });
});
