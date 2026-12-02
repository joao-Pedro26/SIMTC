'use client'

import { useEffect, useState } from 'react'
import { Loader2 } from 'lucide-react'
import { clientApi } from '@/lib/client-api'
import { assessmentTimesFromSaved } from '@/lib/assessment-times'
import { formatCpf } from '@/lib/utils'
import { CNH_CATEGORIES } from '@/lib/validate-cpf'
import type { TrainingParticipant } from './types'
// Mesmo visual dos outros diálogos da aba (confirmação da avaliação, horários)
import dialogStyles from './assessment-confirm-dialog.module.css'
import styles from './edit-participant-modal.module.css'

/** "20/11/2026, 08:30–09:10": para o `title` do botão de corrigir horário. */
export function formatAssessmentWhen(a: NonNullable<TrainingParticipant['assessment']>): string {
  const t = assessmentTimesFromSaved(a)
  const date = t.date.split('-').reverse().join('/')
  return t.end ? `${date}, ${t.start}–${t.end}` : `${date}, ${t.start}`
}

interface EditParticipantModalProps {
  /** Sempre a versão atual da lista: o preview some quando `hasSignature` vira `false`. */
  participant: TrainingParticipant
  /** Regra de edição da aba (sessão planejada ou em andamento): só libera "Remover assinatura". */
  canEdit: boolean
  /** Há avaliação salva e o participante não está em avaliação (e o usuário pode corrigir horário). */
  hasAssessmentToEdit: boolean
  onClose: () => void
  onSaved: (documentsCleared: boolean) => void
  onEditTimes: () => void
  onRemoveSignature: () => void
}

/** Mesma regra do formulário de inscrição: ano com 4 dígitos começando em 20. */
function isValidExpiration(value: string): boolean {
  return /^20\d{2}-\d{2}-\d{2}$/.test(value)
}

function isExpired(value: string): boolean {
  return isValidExpiration(value) && value < new Date().toISOString().slice(0, 10)
}

/**
 * Corrige nome, e-mail e CNH de um participante (ADMIN), com o preview da
 * assinatura e as outras correções (horário da avaliação, remover assinatura)
 * reunidas num lugar só. O CPF só aparece, não se edita.
 */
export function EditParticipantModal({
  participant,
  canEdit,
  hasAssessmentToEdit,
  onClose,
  onSaved,
  onEditTimes,
  onRemoveSignature,
}: EditParticipantModalProps) {
  const original = {
    name: participant.name,
    email: participant.email ?? '',
    cnhCategory: participant.cnhCategory ?? '',
    cnhExpiration: participant.cnhExpiration ?? '',
  }
  const [name, setName] = useState(original.name)
  const [email, setEmail] = useState(original.email)
  const [cnhCategory, setCnhCategory] = useState(original.cnhCategory)
  const [cnhExpiration, setCnhExpiration] = useState(original.cnhExpiration)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  const [signatureUrl, setSignatureUrl] = useState<string | null>(null)
  const [signatureState, setSignatureState] = useState<'idle' | 'loading' | 'ready' | 'failed'>('idle')

  const nameInvalid = name.trim() === ''
  const emailInvalid = email.trim() !== '' && !/^\S+@\S+\.\S+$/.test(email.trim())
  const expirationInvalid = cnhExpiration !== '' && !isValidExpiration(cnhExpiration)
  const changed =
    name.trim() !== original.name ||
    email.trim() !== original.email ||
    cnhCategory !== original.cnhCategory ||
    cnhExpiration !== original.cnhExpiration
  const canSave = !saving && changed && !nameInvalid && !emailInvalid && !expirationInvalid

  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape' && !saving) onClose()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [saving, onClose])

  // Preview da assinatura: a URL é assinada e de curta duração, então se busca
  // ao abrir (e de novo se a assinatura mudar), nunca se guarda.
  useEffect(() => {
    if (!participant.hasSignature) {
      setSignatureUrl(null)
      setSignatureState('idle')
      return
    }
    let cancelled = false
    setSignatureState('loading')
    clientApi
      .get<{ url: string | null }>(`/participants/${participant.id}/signature`)
      .then((res) => {
        if (cancelled) return
        setSignatureUrl(res.url)
        setSignatureState(res.url ? 'ready' : 'failed')
      })
      .catch(() => {
        if (!cancelled) setSignatureState('failed')
      })
    return () => {
      cancelled = true
    }
  }, [participant.id, participant.hasSignature])

  async function handleSave() {
    if (!canSave) return
    // Só os campos alterados; vazio vira `null` (limpa) em e-mail e CNH.
    const body: Record<string, string | null> = {}
    if (name.trim() !== original.name) body.name = name.trim()
    if (email.trim() !== original.email) body.email = email.trim() || null
    if (cnhCategory !== original.cnhCategory) body.cnhCategory = cnhCategory || null
    if (cnhExpiration !== original.cnhExpiration) body.cnhExpiration = cnhExpiration || null

    setSaving(true)
    setError('')
    try {
      const res = await clientApi.patch<{ documentsCleared?: boolean }>(`/participants/${participant.id}`, body)
      onSaved(res.documentsCleared === true)
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Erro ao salvar os dados do participante')
      setSaving(false)
    }
  }

  const showOtherActions = hasAssessmentToEdit || (participant.hasSignature === true && canEdit)

  return (
    <div className={dialogStyles.overlay} role="dialog" aria-modal="true" aria-labelledby="edit-participant-title">
      <div className={`${dialogStyles.dialog} ${styles.dialog}`}>
        <h2 id="edit-participant-title" className={dialogStyles.title}>
          Editar participante — {participant.name}
        </h2>
        <p className={styles.cpf}>CPF {formatCpf(participant.cpf)} (não pode ser alterado)</p>

        <div className={styles.fields}>
          <div className={styles.field}>
            <label className={styles.label} htmlFor="edit-participant-name">Nome</label>
            <input
              id="edit-participant-name"
              className={`${styles.input} ${nameInvalid ? styles.inputInvalid : ''}`}
              value={name}
              onChange={(e) => setName(e.target.value)}
              disabled={saving}
            />
            {nameInvalid && <span className={styles.fieldError}>O nome não pode ficar vazio.</span>}
          </div>

          <div className={styles.field}>
            <label className={styles.label} htmlFor="edit-participant-email">E-mail</label>
            <input
              id="edit-participant-email"
              type="email"
              className={`${styles.input} ${emailInvalid ? styles.inputInvalid : ''}`}
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              disabled={saving}
            />
            {emailInvalid && <span className={styles.fieldError}>E-mail inválido.</span>}
          </div>

          <div className={styles.row}>
            <div className={styles.field}>
              <label className={styles.label} htmlFor="edit-participant-cnh-category">Categoria da CNH</label>
              <select
                id="edit-participant-cnh-category"
                className={styles.input}
                value={cnhCategory}
                onChange={(e) => setCnhCategory(e.target.value)}
                disabled={saving}
              >
                <option value="">—</option>
                {CNH_CATEGORIES.map((c) => (
                  <option key={c} value={c}>{c}</option>
                ))}
              </select>
            </div>
            <div className={styles.field}>
              <label className={styles.label} htmlFor="edit-participant-cnh-expiration">Validade da CNH</label>
              <input
                id="edit-participant-cnh-expiration"
                type="date"
                className={`${styles.input} ${expirationInvalid ? styles.inputInvalid : ''}`}
                value={cnhExpiration}
                onChange={(e) => setCnhExpiration(e.target.value)}
                disabled={saving}
              />
              {expirationInvalid && <span className={styles.fieldError}>Data inválida.</span>}
              {!expirationInvalid && isExpired(cnhExpiration) && <span className={styles.fieldHint}>CNH vencida.</span>}
            </div>
          </div>
        </div>

        {participant.hasSignature && (
          <div className={styles.section}>
            <h3 className={styles.sectionTitle}>Assinatura</h3>
            <div className={styles.signatureFrame}>
              {signatureState === 'ready' && signatureUrl ? (
                // eslint-disable-next-line @next/next/no-img-element
                <img className={styles.signatureImg} src={signatureUrl} alt={`Assinatura de ${participant.name}`} />
              ) : signatureState === 'failed' ? (
                <span className={styles.signaturePlaceholder}>Não foi possível carregar a assinatura.</span>
              ) : (
                <span className={styles.signaturePlaceholder}>Carregando assinatura…</span>
              )}
            </div>
            <span className={styles.signatureCaption}>Assinatura da inscrição</span>
          </div>
        )}

        {showOtherActions && (
          <div className={styles.section}>
            <h3 className={styles.sectionTitle}>Outras correções</h3>
            <div className={styles.otherActions}>
              {hasAssessmentToEdit && participant.assessment && (
                <button
                  type="button"
                  className={styles.otherBtn}
                  onClick={onEditTimes}
                  disabled={saving}
                  title={`Avaliação em ${formatAssessmentWhen(participant.assessment)}`}
                >
                  Corrigir data e horário da avaliação
                </button>
              )}
              {participant.hasSignature && canEdit && (
                <button
                  type="button"
                  className={`${styles.otherBtn} ${styles.otherBtnDanger}`}
                  onClick={onRemoveSignature}
                  disabled={saving}
                >
                  Remover assinatura
                </button>
              )}
            </div>
          </div>
        )}

        {error && <p className={dialogStyles.timesError} role="alert">{error}</p>}

        <div className={dialogStyles.actions}>
          <button className={dialogStyles.cancelBtn} onClick={onClose} disabled={saving}>
            Cancelar
          </button>
          <button className={dialogStyles.confirmBtn} onClick={handleSave} disabled={!canSave}>
            {saving ? (
              <span className={dialogStyles.savingRow}>
                <Loader2 size={14} className={dialogStyles.savingSpinner} />
                Salvando…
              </span>
            ) : (
              'Salvar'
            )}
          </button>
        </div>
      </div>
    </div>
  )
}
