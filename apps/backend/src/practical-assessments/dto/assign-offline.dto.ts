import { Type } from 'class-transformer';
import {
  ArrayMaxSize,
  ArrayMinSize,
  IsArray,
  IsISO8601,
  IsOptional,
  IsString,
  ValidateNested,
} from 'class-validator';

/** Uma reserva feita pelo app sem internet. */
export class OfflineClaimDto {
  @IsString()
  participantId!: string;

  /**
   * O `startTime` da avaliação que o aparelho viu no participante, ou
   * `null`/ausente se ele não tinha avaliação. É a identidade da rodada: se a
   * avaliação atual for outra, alguém avaliou no meio do caminho.
   */
  @IsOptional()
  @IsISO8601({ strict: true })
  knownAssessmentStartTime?: string | null;
}

export class AssignOfflineDto {
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(200)
  @ValidateNested({ each: true })
  @Type(() => OfflineClaimDto)
  claims!: OfflineClaimDto[];
}
