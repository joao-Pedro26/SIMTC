import { ConflictException, HttpException, HttpStatus } from '@nestjs/common';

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
 * Códigos de recusa da edição de uma avaliação concluída
 * (`POST /practical-assessments/:id/edit`). O app mobile os reconhece e mostra
 * um motivo próprio: não mude os valores.
 */
export const EDIT_REFUSAL_NOT_OWNER = 'NOT_OWNER';
export const EDIT_REFUSAL_SESSION_CLOSED = 'SESSION_CLOSED';
export const EDIT_REFUSAL_IN_REASSESSMENT = 'IN_REASSESSMENT';
export const EDIT_REFUSAL_REVISION_CONFLICT = 'REVISION_CONFLICT';
export const EDIT_REFUSAL_NOT_FOUND = 'NOT_FOUND';

/**
 * Recusa da edição: 409 (ou 404, avaliação inexistente) com o `code` no
 * CORPO da resposta, ao lado da mensagem — a edição é um pedido só, e não um
 * lote como o `sync`, que leva o código item a item.
 */
export class AssessmentEditRefusedException extends HttpException {
  constructor(
    status: HttpStatus.CONFLICT | HttpStatus.NOT_FOUND,
    readonly code: string,
    message: string,
  ) {
    super({ statusCode: status, message, code }, status);
  }
}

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
