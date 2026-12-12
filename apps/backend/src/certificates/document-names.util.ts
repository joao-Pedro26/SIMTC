/** Regra única dos nomes de arquivo que o usuário recebe ao baixar documentos. */

export type DocumentKind = 'certificado' | 'relatorio';

/** Sem acentos nem símbolos, espaços viram `_`. */
export function sanitizeName(name: string, fallback: string): string {
  return (
    name
      .normalize('NFD')
      .replace(/[̀-ͯ]/g, '')
      .replace(/[^a-zA-Z0-9 ]/g, '')
      .trim()
      .replace(/\s+/g, '_') || fallback
  );
}

export function documentFileName(baseName: string, kind: DocumentKind): string {
  return `${baseName}-${kind}.pdf`;
}

/**
 * Nome-base da pessoa dentro de um ZIP. Homônimos ganham o fim do id; a
 * comparação ignora maiúsculas porque Windows e Mac sobrescreveriam o arquivo.
 */
export function uniqueBaseName(personName: string, id: string, used: Set<string>): string {
  let baseName = sanitizeName(personName, 'participante');
  if (used.has(baseName.toLowerCase())) baseName = `${baseName}_${id.slice(-6)}`;
  used.add(baseName.toLowerCase());
  return baseName;
}

/** `AAAA-MM-DD-Empresa-lista-presenca.pdf` (sem data, só a empresa). Data de calendário, em UTC. */
export function attendanceListFileName(date: Date | null, companyName: string): string {
  const company = sanitizeName(companyName, 'treinamento');
  return date
    ? `${date.toISOString().slice(0, 10)}-${company}-lista-presenca.pdf`
    : `${company}-lista-presenca.pdf`;
}

/** `AAAA-MM-DD-Empresa.zip`. A data do treinamento é de calendário, gravada em UTC. */
export function zipFileName(date: Date | null, companyName: string): string {
  const company = sanitizeName(companyName, 'documentos');
  return date ? `${date.toISOString().slice(0, 10)}-${company}.zip` : `${company}.zip`;
}
