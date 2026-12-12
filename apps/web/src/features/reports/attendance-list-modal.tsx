'use client'

import { useEffect, useMemo, useRef, useState } from 'react'
import { Loader2 } from 'lucide-react'
import { clientApi } from '@/lib/client-api'
import {
  ATTENDANCE_LIST_LABEL,
  ATTENDANCE_MAX_ITEMS,
  ATTENDANCE_MAX_ITEM_LENGTH,
  contentItemsToChecklist,
  formatGeneratedAt,
} from './attendance-list'
// Mesmo visual dos outros diálogos do admin (confirmação da avaliação, editar participante)
import dialogStyles from '@/features/training-sessions/assessment-confirm-dialog.module.css'
import styles from './attendance-list-modal.module.css'

interface AttendanceListModalProps {
  session: {
    id: string
    date: string | null
    course: { contentItems?: unknown }
    participants: Array<{ id: string; participant: { name: string; hasSignature: boolean } }>
    attendanceListGeneratedAt: string | null
  }
  onClose: () => void
  /** Chamado depois que o backend gerou e guardou o PDF. */
  onGenerated: () => void
}

interface ChecklistItem {
  key: number
  text: string
  checked: boolean
}

function formatDate(dateStr: string | null): string {
  if (!dateStr) return '—'
  const [year, month, day] = dateStr.split('T')[0].split('-')
  if (!year || !month || !day) return '—'
  return `${day}/${month}/${year}`
}

/**
 * Escolhe os itens abordados e os presentes e pede ao backend o PDF da lista
 * de presença (ADMIN). Nome, ordem e assinatura dos presentes o backend busca
 * sozinho: daqui só vão os ids dos inscritos marcados.
 */
export function AttendanceListModal({ session, onClose, onGenerated }: AttendanceListModalProps) {
  const nextKey = useRef(0)
  const [items, setItems] = useState<ChecklistItem[]>(() =>
    contentItemsToChecklist(session.course.contentItems).map((text) => ({
      key: nextKey.current++,
      text,
      checked: true,
    })),
  )
  const [newItem, setNewItem] = useState('')

  const people = useMemo(() => {
    const collator = new Intl.Collator('pt-BR')
    return [...session.participants].sort((a, b) => collator.compare(a.participant.name, b.participant.name))
  }, [session.participants])
  const [present, setPresent] = useState<Set<string>>(() => new Set(session.participants.map((p) => p.id)))

  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  const checkedItems = items.filter((i) => i.checked)
  const tooManyItems = checkedItems.length > ATTENDANCE_MAX_ITEMS
  const canGenerate = !saving && present.size > 0 && !tooManyItems

  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape' && !saving) onClose()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [saving, onClose])

  function toggleItem(key: number) {
    setItems((prev) => prev.map((i) => (i.key === key ? { ...i, checked: !i.checked } : i)))
  }

  function addItem() {
    const text = newItem.trim()
    if (!text) return
    setItems((prev) => [...prev, { key: nextKey.current++, text, checked: true }])
    setNewItem('')
  }

  function togglePerson(id: string) {
    setPresent((prev) => {
      const next = new Set(prev)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  async function handleGenerate() {
    if (!canGenerate) return
    setSaving(true)
    setError('')
    try {
      await clientApi.post(`/reports/training-sessions/${session.id}/attendance-list`, {
        items: checkedItems.map((i) => i.text),
        trainingParticipantIds: people.filter((p) => present.has(p.id)).map((p) => p.id),
      })
      onGenerated()
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Erro ao gerar a lista de presença')
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className={dialogStyles.overlay} role="dialog" aria-modal="true" aria-labelledby="attendance-list-title">
      <div className={`${dialogStyles.dialog} ${styles.dialog}`}>
        <h2 id="attendance-list-title" className={dialogStyles.title}>
          Gerar {ATTENDANCE_LIST_LABEL.toLowerCase()}
        </h2>
        <p className={styles.date}>Data do treinamento: {formatDate(session.date)}</p>

        {session.attendanceListGeneratedAt && (
          <p className={styles.warning}>
            Gerar de novo substitui a lista atual, inclusive a que o cliente vê no portal.
            {' '}A atual foi gerada em {formatGeneratedAt(session.attendanceListGeneratedAt)}.
          </p>
        )}

        <div className={styles.section}>
          <div className={styles.sectionHeader}>
            <h3 className={styles.sectionTitle}>Itens abordados</h3>
            <span className={`${styles.counter} ${tooManyItems ? styles.counterOver : ''}`}>
              {checkedItems.length} de {ATTENDANCE_MAX_ITEMS} itens marcados
            </span>
          </div>
          {tooManyItems && (
            <p className={styles.error}>
              A lista aceita no máximo {ATTENDANCE_MAX_ITEMS} itens. Desmarque alguns para gerar o PDF.
            </p>
          )}
          {items.length > 0 && (
            <ul className={styles.list}>
              {items.map((item) => (
                <li key={item.key}>
                  <label className={styles.option}>
                    <input
                      type="checkbox"
                      checked={item.checked}
                      onChange={() => toggleItem(item.key)}
                      disabled={saving}
                    />
                    <span className={styles.optionText}>{item.text}</span>
                  </label>
                </li>
              ))}
            </ul>
          )}
          <div className={styles.addRow}>
            <input
              className={styles.input}
              aria-label="Adicionar item"
              placeholder="Adicionar item"
              maxLength={ATTENDANCE_MAX_ITEM_LENGTH}
              value={newItem}
              onChange={(e) => setNewItem(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault()
                  addItem()
                }
              }}
              disabled={saving}
            />
            <button
              type="button"
              className={styles.addBtn}
              onClick={addItem}
              disabled={saving || newItem.trim() === ''}
            >
              Adicionar
            </button>
          </div>
        </div>

        <div className={styles.section}>
          <div className={styles.sectionHeader}>
            <h3 className={styles.sectionTitle}>Participantes presentes</h3>
            <span className={styles.counter}>
              {present.size} de {people.length} presentes
            </span>
          </div>
          <div className={styles.toolbar}>
            <button
              type="button"
              className={styles.linkBtn}
              onClick={() => setPresent(new Set(people.map((p) => p.id)))}
              disabled={saving || present.size === people.length}
            >
              Marcar todos
            </button>
            <button
              type="button"
              className={styles.linkBtn}
              onClick={() => setPresent(new Set())}
              disabled={saving || present.size === 0}
            >
              Desmarcar todos
            </button>
          </div>
          <ul className={styles.list}>
            {people.map((tp) => (
              <li key={tp.id}>
                <label className={styles.option}>
                  <input
                    type="checkbox"
                    checked={present.has(tp.id)}
                    onChange={() => togglePerson(tp.id)}
                    disabled={saving}
                  />
                  <span className={styles.optionText}>{tp.participant.name}</span>
                  {!tp.participant.hasSignature && <span className={styles.tag}>sem assinatura</span>}
                </label>
              </li>
            ))}
          </ul>
        </div>

        {error && <p className={dialogStyles.timesError} role="alert">{error}</p>}

        <div className={dialogStyles.actions}>
          <button className={dialogStyles.cancelBtn} onClick={onClose} disabled={saving}>
            Cancelar
          </button>
          <button className={dialogStyles.confirmBtn} onClick={handleGenerate} disabled={!canGenerate}>
            {saving ? (
              <span className={dialogStyles.savingRow}>
                <Loader2 size={14} className={dialogStyles.savingSpinner} />
                Gerando…
              </span>
            ) : (
              'Gerar PDF'
            )}
          </button>
        </div>
      </div>
    </div>
  )
}
