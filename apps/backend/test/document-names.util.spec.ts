import {
  sanitizeName,
  documentFileName,
  uniqueBaseName,
  zipFileName,
  attendanceListFileName,
} from 'src/certificates/document-names.util';

describe('nomes dos documentos baixados', () => {
  it('remove acentos e símbolos e troca espaços por _', () => {
    expect(sanitizeName('João da Silva', 'x')).toBe('Joao_da_Silva');
    expect(sanitizeName('João da Conceição', 'x')).toBe('Joao_da_Conceicao');
  });

  it('usa o nome padrão quando não sobra nada', () => {
    expect(sanitizeName('  ***  ', 'participante')).toBe('participante');
  });

  it('monta o nome do certificado e do relatório', () => {
    expect(documentFileName('Joao', 'certificado')).toBe('Joao-certificado.pdf');
    expect(documentFileName('Joao', 'relatorio')).toBe('Joao-relatorio.pdf');
  });

  it('dá sufixo a homônimos, mesmo com maiúsculas diferentes', () => {
    const used = new Set<string>();
    expect(uniqueBaseName('ROSA SILVA', 'tp-aaaaaa', used)).toBe('ROSA_SILVA');
    expect(uniqueBaseName('Rosa Silva', 'tp-bbbbbb', used)).toBe('Rosa_Silva_bbbbbb');
  });

  it('nomeia o ZIP com a data do treinamento (UTC) e a empresa', () => {
    expect(zipFileName(new Date('2026-12-02T00:00:00Z'), 'CMPC')).toBe('2026-12-02-CMPC.zip');
  });

  it('sem data, o ZIP leva só a empresa, sem caracteres inválidos', () => {
    expect(zipFileName(null, 'CMPC')).toBe('CMPC.zip');
    expect(zipFileName(null, 'Transportes São José S/A')).toBe('Transportes_Sao_Jose_SA.zip');
  });

  it('nomeia a lista de presença com a data (UTC) e a empresa', () => {
    expect(attendanceListFileName(new Date('2026-12-02T00:00:00Z'), 'CMPC')).toBe(
      '2026-12-02-CMPC-lista-presenca.pdf',
    );
  });

  it('sem data a lista leva só a empresa; sem empresa legível, "treinamento"', () => {
    expect(attendanceListFileName(null, 'Transportes São José S/A')).toBe(
      'Transportes_Sao_Jose_SA-lista-presenca.pdf',
    );
    expect(attendanceListFileName(null, '***')).toBe('treinamento-lista-presenca.pdf');
  });
});
