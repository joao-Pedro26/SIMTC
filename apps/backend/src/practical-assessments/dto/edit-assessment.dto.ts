import { Type } from 'class-transformer';
import {
  ArrayMaxSize,
  IsArray,
  IsInt,
  IsISO8601,
  IsNotEmpty,
  IsOptional,
  IsString,
  Min,
  ValidateNested,
} from 'class-validator';

/** Uma falta da avaliação corrigida: a nota escolhida e a observação do instrutor. */
export class EditAssessmentItemDto {
  @IsString()
  @IsNotEmpty()
  infractionNoteId!: string;

  /** Opcional e nunca recusada por tamanho: é saneada por `normalizeObservation`. */
  @IsOptional()
  observation?: string | null;
}

/**
 * Correção, pelo consultor que avaliou (ou pelo ADMIN), das faltas (e, se
 * vier, do horário) de uma avaliação já aceita. As faltas enviadas SUBSTITUEM
 * as atuais.
 */
export class EditAssessmentDto {
  /** A `revision` que o aparelho viu quando montou a correção. */
  @IsInt()
  @Min(0)
  knownRevision!: number;

  @IsArray()
  @ArrayMaxSize(200)
  @ValidateNested({ each: true })
  @Type(() => EditAssessmentItemDto)
  items!: EditAssessmentItemDto[];

  /**
   * Início e fim corrigidos (02/12/2026). Ausentes (app anterior), o horário
   * gravado não muda.
   */
  @IsOptional()
  @IsISO8601()
  startTime?: string;

  @IsOptional()
  @IsISO8601()
  endTime?: string;
}
