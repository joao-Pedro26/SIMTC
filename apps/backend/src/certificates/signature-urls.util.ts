import { StorageService } from '../storage/storage.service';
import { SIGNATURE_BUCKET } from '../participants/signature.constants';

/** Validade da URL assinada da assinatura: basta para o Chromium renderizar o PDF. */
export const SIGNATURE_URL_TTL_SECONDS = 300;

/**
 * Resolve o caminho da assinatura do participante (bucket privado) numa URL
 * assinada temporária. Sem caminho não chama o Storage; falha no Storage devolve
 * null, e o PDF sai com a assinatura em branco.
 */
export async function participantSignatureUrl(
  storage: Pick<StorageService, 'getSignedUrl'>,
  signaturePath: string | null | undefined,
): Promise<string | null> {
  if (!signaturePath) return null;
  return storage
    .getSignedUrl(SIGNATURE_BUCKET, signaturePath, SIGNATURE_URL_TTL_SECONDS)
    .catch(() => null);
}
