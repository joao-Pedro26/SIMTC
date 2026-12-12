import { clientApi } from '@/lib/client-api'

export const ATTENDANCE_LIST_LABEL = 'Lista de presença'
export const ATTENDANCE_MAX_ITEMS = 40
export const ATTENDANCE_MAX_ITEM_LENGTH = 300

/**
 * Baixa o PDF guardado da lista de presença (signed URL de curta duração). Erro propaga.
 * A URL já vem com o nome do arquivo e força o download, então basta seguir um link
 * sem `target`: a página fica onde está. Um `window.open` aqui seria bloqueado como
 * pop-up quando chamado depois da geração (o clique do usuário já "expirou").
 */
export async function downloadAttendanceList(sessionId: string): Promise<void> {
  const { url } = await clientApi.get<{ url: string }>(
    `/reports/training-sessions/${sessionId}/attendance-list/download-url`,
  )
  const link = document.createElement('a')
  link.href = url
  link.rel = 'noopener noreferrer'
  document.body.appendChild(link)
  link.click()
  link.remove()
}

/** "07/12/2026 14:32", no fuso do navegador. */
export function formatGeneratedAt(iso: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return '—'
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${pad(d.getDate())}/${pad(d.getMonth() + 1)}/${d.getFullYear()} ${pad(d.getHours())}:${pad(d.getMinutes())}`
}

/**
 * Os `contentItems` do curso são linhas `{ left, right? }` (duas colunas).
 * Cada linha vira até dois itens: o texto de `left` e depois o de `right`,
 * sem vazios. Qualquer outro formato vira lista vazia.
 */
export function contentItemsToChecklist(contentItems: unknown): string[] {
  if (!Array.isArray(contentItems)) return []
  const result: string[] = []
  for (const row of contentItems) {
    if (!row || typeof row !== 'object') continue
    const { left, right } = row as { left?: unknown; right?: unknown }
    for (const value of [left, right]) {
      if (typeof value !== 'string') continue
      const text = value.trim()
      if (text) result.push(text)
    }
  }
  return result
}
