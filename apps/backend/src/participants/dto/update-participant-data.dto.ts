import { Transform } from 'class-transformer';
import { IsEmail, IsIn, IsNotEmpty, IsString, Matches, MaxLength, Validate, ValidateIf, ValidatorConstraint, ValidatorConstraintInterface } from 'class-validator';
import { CNH_CATEGORIES } from '../cnh.constants';

/** `AAAA-MM-DD` de um dia que existe e de um ano plausível para uma CNH. */
@ValidatorConstraint({ name: 'isCalendarDate', async: false })
class IsCalendarDate implements ValidatorConstraintInterface {
  validate(value: unknown): boolean {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
    if (Number(value.slice(0, 4)) < 1900) return false;
    const date = new Date(`${value}T00:00:00.000Z`);
    return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
  }

  defaultMessage(): string {
    return 'Validade da CNH inválida (use AAAA-MM-DD, um dia que existe)';
  }
}

/**
 * Correção dos dados do cadastro pelo admin. Campo ausente = não muda; `null`
 * limpa e-mail e CNH. O nome nunca é `null` nem vazio. O CPF não se edita.
 */
export class UpdateParticipantDataDto {
  @ValidateIf((_, value) => value !== undefined)
  @Transform(({ value }) => (typeof value === 'string' ? value.trim() : value))
  @IsString()
  @IsNotEmpty({ message: 'O nome não pode ficar vazio' })
  @MaxLength(200)
  name?: string;

  @ValidateIf((_, value) => value !== undefined && value !== null)
  @IsEmail({}, { message: 'E-mail inválido' })
  email?: string | null;

  @ValidateIf((_, value) => value !== undefined && value !== null)
  @IsIn(CNH_CATEGORIES, { message: `Categoria de CNH inválida (use: ${CNH_CATEGORIES.join(', ')})` })
  cnhCategory?: string | null;

  @ValidateIf((_, value) => value !== undefined && value !== null)
  @Matches(/^\d{4}-\d{2}-\d{2}$/, { message: 'Validade da CNH inválida (use AAAA-MM-DD)' })
  @Validate(IsCalendarDate)
  cnhExpiration?: string | null;
}
