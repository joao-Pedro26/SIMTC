'use client'

import { useEffect, useRef, useState, type FormEvent, type KeyboardEvent } from 'react'
import { useRouter } from 'next/navigation'
import { Loader2 } from 'lucide-react'
import { getApprovalLabel } from '@simtc/shared-types'
import { clientApi } from '@/lib/client-api'
import { formatCpf } from '@/lib/utils'
import { PageTitle } from '@/components/header/page-title'
import { Button } from '@/components/ui/button/button'
import type { TrainingStatus } from '@/features/training-sessions/types'
import styles from './page.module.css'

// ─── Tipos do contrato de GET /reports/participants/search ────

type ParticipationType = 'SOMENTE_TEORICA' | 'TEORICA_E_PRATICA'
type ParticipantStatus = 'PENDENTE' | 'EM_AVALIACAO' | 'APROVADO' | 'NAO_RECOMENDADO'

interface SearchTraining {
  id: string
  participationType: ParticipationType
  status: ParticipantStatus
  assessment: { score: number | null } | null
  certificate: { id: string } | null
  training: {
    id: string
    date: string | null
    city: string
    state: string
    status: TrainingStatus
    company: { id: string; name: string }
    course: { id: string; name: string }
  }
}

interface SearchPerson {
  id: string
  name: string
  cpf: string
  email: string | null
  cnhCategory: string | null
  cnhExpiration: string | null
  createdAt: string
  hasSignature: boolean
  trainings: SearchTraining[]
}

// ─── Helpers ──────────────────────────────────────────────────

const SEARCH_LIMIT = 20
const SHORT_QUERY_HINT = 'Digite pelo menos 3 letras do nome ou o CPF completo'
/** Espera depois da última tecla antes de buscar as sugestões. */
const SUGGEST_DEBOUNCE_MS = 300
const SUGGESTIONS_ID = 'participant-suggestions'

function searchParticipants(q: string): Promise<SearchPerson[]> {
  return clientApi.get<SearchPerson[]>(`/reports/participants/search?q=${encodeURIComponent(q)}`)
}

function formatDate(dateStr?: string | null): string {
  if (!dateStr) return '—'
  const [year, month, day] = dateStr.split('T')[0].split('-')
  if (!year || !month || !day) return '—'
  return `${day}/${month}/${year}`
}

function formatCnh(person: SearchPerson): string {
  const parts = [person.cnhCategory, person.cnhExpiration ? formatDate(person.cnhExpiration) : null].filter(Boolean)
  return parts.length > 0 ? parts.join(' · ') : '—'
}

// Mesma regra do backend: 11 dígitos = CPF; senão, pelo menos 3 caracteres de nome.
function validateQuery(raw: string): { ok: true; q: string; isCpf: boolean } | { ok: false } {
  const trimmed = raw.trim()
  if (trimmed.replace(/\D/g, '').length === 11) return { ok: true, q: trimmed, isCpf: true }
  if (trimmed.length >= 3) return { ok: true, q: trimmed, isCpf: false }
  return { ok: false }
}

const participantStatusLabels: Record<ParticipantStatus, string> = {
  PENDENTE: 'Pendente',
  EM_AVALIACAO: 'Em Avaliação',
  APROVADO: 'Aprovado',
  NAO_RECOMENDADO: 'Não Recomendado',
}

function ScoreBadge({ training }: { training: SearchTraining }) {
  if (training.participationType === 'SOMENTE_TEORICA') {
    return <span className={`${styles.badge} ${styles.badgePending}`}>Teoria</span>
  }
  const raw = training.assessment?.score
  if (raw == null) {
    return <span className={`${styles.badge} ${styles.badgePending}`}>—</span>
  }
  const score = Math.round(raw)
  const cls = score >= 70 ? styles.badgeApproved : styles.badgeFailed
  return <span className={`${styles.badge} ${cls}`}>{getApprovalLabel(score)} ({score}%)</span>
}

function CertBadge({ has }: { has: boolean }) {
  return has
    ? <span className={`${styles.badge} ${styles.badgeCert}`}>Gerado</span>
    : <span className={`${styles.badge} ${styles.badgeNoCert}`}>—</span>
}

// ─── Página ───────────────────────────────────────────────────

export default function BuscarTreinandoPage() {
  const router = useRouter()
  const [query, setQuery] = useState('')
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState('')
  const [hint, setHint] = useState('')
  const [results, setResults] = useState<SearchPerson[] | null>(null)
  const [limited, setLimited] = useState(false)

  // Autocompletar: sugestões da mesma busca, enquanto digita
  const [suggestions, setSuggestions] = useState<SearchPerson[]>([])
  const [suggestOpen, setSuggestOpen] = useState(false)
  const [active, setActive] = useState(-1) // -1 = nenhuma destacada: Enter faz a busca completa
  const suggestSeq = useRef(0) // só a resposta da última consulta vale
  const pickedQuery = useRef<string | null>(null) // texto posto no campo ao escolher (não busca de novo)
  const wrapperRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (query === pickedQuery.current) return
    const seq = ++suggestSeq.current
    const check = validateQuery(query)
    if (!check.ok) {
      setSuggestions([])
      setSuggestOpen(false)
      return
    }
    const timer = setTimeout(() => {
      searchParticipants(check.q)
        .then((data) => {
          if (seq !== suggestSeq.current) return
          setSuggestions(data)
          setActive(-1)
          setSuggestOpen(true)
        })
        .catch(() => {
          // Erro só nas sugestões fica quieto: a busca completa mostra a mensagem.
          if (seq !== suggestSeq.current) return
          setSuggestions([])
          setSuggestOpen(false)
        })
    }, SUGGEST_DEBOUNCE_MS)
    return () => clearTimeout(timer)
  }, [query])

  useEffect(() => {
    function onClickOutside(e: MouseEvent) {
      if (!wrapperRef.current?.contains(e.target as Node)) setSuggestOpen(false)
    }
    document.addEventListener('mousedown', onClickOutside)
    return () => document.removeEventListener('mousedown', onClickOutside)
  }, [])

  function closeSuggestions() {
    suggestSeq.current++ // descarta sugestão que ainda esteja a caminho
    setSuggestOpen(false)
    setActive(-1)
  }

  function pickSuggestion(person: SearchPerson) {
    closeSuggestions()
    pickedQuery.current = person.name
    setQuery(person.name)
    setHint('')
    setError('')
    setResults([person])
    setLimited(false)
  }

  function handleInputKeyDown(e: KeyboardEvent<HTMLInputElement>) {
    if (e.key === 'Escape') {
      setSuggestOpen(false)
      return
    }
    if (!suggestOpen || suggestions.length === 0) return
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      setActive((i) => (i + 1) % suggestions.length)
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      setActive((i) => (i <= 0 ? suggestions.length - 1 : i - 1))
    } else if (e.key === 'Enter' && active >= 0) {
      e.preventDefault()
      pickSuggestion(suggestions[active])
    }
  }

  async function handleSearch(e: FormEvent) {
    e.preventDefault()
    if (loading) return
    closeSuggestions()

    const check = validateQuery(query)
    if (!check.ok) {
      setHint(SHORT_QUERY_HINT)
      setError('')
      setResults(null)
      return
    }

    setHint('')
    setError('')
    setLoading(true)
    try {
      const data = await searchParticipants(check.q)
      setResults(data)
      setLimited(!check.isCpf && data.length >= SEARCH_LIMIT)
    } catch (err) {
      setResults(null)
      setError(err instanceof Error ? err.message : 'Erro ao buscar treinando')
    } finally {
      setLoading(false)
    }
  }

  function openTraining(id: string) {
    router.push(`/reports/${id}`)
  }

  function handleRowKeyDown(e: KeyboardEvent<HTMLTableRowElement>, id: string) {
    if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault()
      openTraining(id)
    }
  }

  return (
    <div className={styles.page}>
      <PageTitle title="Buscar Treinando" />

      <form className={styles.searchPanel} onSubmit={handleSearch}>
        <div className={styles.searchField} ref={wrapperRef}>
          <input
            type="text"
            className={styles.searchInput}
            value={query}
            onChange={(e) => {
              pickedQuery.current = null
              setActive(-1) // a lista ainda é da consulta anterior: nada destacado
              setQuery(e.target.value)
            }}
            onKeyDown={handleInputKeyDown}
            onFocus={() => {
              if (suggestions.length > 0 && validateQuery(query).ok) setSuggestOpen(true)
            }}
            placeholder="CPF ou nome do treinando"
            aria-label="CPF ou nome do treinando"
            autoComplete="off"
            role="combobox"
            aria-expanded={suggestOpen}
            aria-controls={SUGGESTIONS_ID}
            aria-autocomplete="list"
            aria-activedescendant={suggestOpen && active >= 0 ? `${SUGGESTIONS_ID}-${active}` : undefined}
          />
          {suggestOpen && (
            <ul id={SUGGESTIONS_ID} className={styles.suggestions} role="listbox">
              {suggestions.length === 0 ? (
                <li className={styles.suggestionEmpty}>Nenhum treinando encontrado.</li>
              ) : (
                suggestions.map((person, i) => {
                  // A busca já devolve os treinamentos do mais recente ao mais antigo.
                  const latest = person.trainings[0]?.training.company.name
                  return (
                    <li
                      key={person.id}
                      id={`${SUGGESTIONS_ID}-${i}`}
                      role="option"
                      aria-selected={i === active}
                      className={`${styles.suggestion} ${i === active ? styles.suggestionActive : ''}`}
                      onMouseEnter={() => setActive(i)}
                      // mousedown (não click) para disparar antes do blur do input
                      onMouseDown={(e) => {
                        e.preventDefault()
                        pickSuggestion(person)
                      }}
                    >
                      <span className={styles.suggestionName}>{person.name}</span>
                      <span className={styles.suggestionMeta}>
                        {formatCpf(person.cpf)}
                        {latest ? ` · ${latest}` : ''}
                      </span>
                    </li>
                  )
                })
              )}
              {suggestions.length >= SEARCH_LIMIT && (
                <li className={styles.suggestionEmpty}>Mostrando os {SEARCH_LIMIT} primeiros. Continue digitando.</li>
              )}
            </ul>
          )}
        </div>
        <Button type="submit" size="sm" disabled={loading}>
          Buscar
        </Button>
      </form>

      {hint && <p className={styles.hint}>{hint}</p>}
      {error && <p className={styles.error} role="alert">{error}</p>}

      {loading && (
        <div className={styles.loading}>
          <Loader2 size={32} style={{ opacity: 0.3 }} />
        </div>
      )}

      {!loading && results !== null && (
        results.length === 0 ? (
          <p className={styles.empty}>Nenhum treinando encontrado.</p>
        ) : (
          <>
            {limited && (
              <p className={styles.hint}>Mostrando os {SEARCH_LIMIT} primeiros. Refine a busca.</p>
            )}
            {results.map((person) => (
              <section key={person.id} className={styles.personCard}>
                <div className={styles.personHeader}>
                  <div className={styles.field}>
                    <span className={styles.label}>Nome</span>
                    <span className={styles.value}>{person.name}</span>
                  </div>
                  <div className={styles.field}>
                    <span className={styles.label}>CPF</span>
                    <span className={styles.value}>{formatCpf(person.cpf)}</span>
                  </div>
                  <div className={styles.field}>
                    <span className={styles.label}>E-mail</span>
                    <span className={styles.value}>{person.email || '—'}</span>
                  </div>
                  <div className={styles.field}>
                    <span className={styles.label}>CNH</span>
                    <span className={styles.value}>{formatCnh(person)}</span>
                  </div>
                </div>

                {person.trainings.length === 0 ? (
                  <p className={styles.emptyInner}>Nenhum treinamento.</p>
                ) : (
                  <div className={styles.tableWrapper}>
                    <table className={styles.table}>
                      <thead>
                        <tr className={styles.headRow}>
                          <th className={styles.th}>Empresa</th>
                          <th className={styles.th}>Curso</th>
                          <th className={styles.th}>Data</th>
                          <th className={styles.th}>Local</th>
                          <th className={`${styles.th} ${styles.center}`}>Tipo</th>
                          <th className={`${styles.th} ${styles.center}`}>Status</th>
                          <th className={`${styles.th} ${styles.center}`}>Nota</th>
                          <th className={`${styles.th} ${styles.center}`}>Certificado</th>
                        </tr>
                      </thead>
                      <tbody>
                        {person.trainings.map((t) => (
                          <tr
                            key={t.id}
                            className={styles.row}
                            tabIndex={0}
                            onClick={() => openTraining(t.training.id)}
                            onKeyDown={(e) => handleRowKeyDown(e, t.training.id)}
                          >
                            <td className={styles.td}>{t.training.company.name}</td>
                            <td className={styles.td}>{t.training.course.name}</td>
                            <td className={styles.td}>{formatDate(t.training.date)}</td>
                            <td className={styles.td}>{t.training.city} / {t.training.state}</td>
                            <td className={`${styles.td} ${styles.center}`}>
                              {t.participationType === 'SOMENTE_TEORICA' ? 'Teoria' : 'Teoria + Prática'}
                            </td>
                            <td className={`${styles.td} ${styles.center}`}>
                              {/* Inscrição em treinamento cancelado não é participação: diz isso. */}
                              {t.training.status === 'CANCELADO'
                                ? 'Treinamento cancelado'
                                : participantStatusLabels[t.status] ?? t.status}
                            </td>
                            <td className={`${styles.td} ${styles.center}`}>
                              <ScoreBadge training={t} />
                            </td>
                            <td className={`${styles.td} ${styles.center}`}>
                              <CertBadge has={t.certificate !== null} />
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>
            ))}
          </>
        )
      )}
    </div>
  )
}
