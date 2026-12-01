import { ConflictException } from '@nestjs/common';

/**
 * Código da recusa "o participante não está mais com quem enviou". O app
 * mobile o reconhece para mostrar um motivo próprio na aba Sincronizar, no
 * lugar do genérico "recusada pelo servidor".
 */
export const SYNC_REFUSAL_NOT_ASSIGNED = 'NOT_ASSIGNED';

/**
 * Códigos de recusa de uma reserva feita sem internet
 * (`POST /practical-assessments/assign-offline`). O app mobile os reconhece
 * para dizer ao consultor por que perdeu o participante: não mude os valores.
 */
export const ASSIGN_REFUSAL_TAKEN = 'TAKEN';
export const ASSIGN_REFUSAL_ALREADY_ASSESSED = 'ALREADY_ASSESSED';
export const ASSIGN_REFUSAL_SESSION_CLOSED = 'SESSION_CLOSED';
export const ASSIGN_REFUSAL_NOT_ASSESSABLE = 'NOT_ASSESSABLE';
export const ASSIGN_REFUSAL_NOT_FOUND = 'NOT_FOUND';

/**
 * Recusa de uma avaliação no `POST /practical-assessments/sync` que leva um
 * código além da mensagem. O código sai no item da resposta (`code`), ao lado
 * de `error`.
 */
export class SyncRefusedException extends ConflictException {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}
