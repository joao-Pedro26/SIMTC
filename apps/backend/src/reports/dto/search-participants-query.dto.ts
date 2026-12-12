import { ApiProperty } from '@nestjs/swagger';
import { IsString, MaxLength } from 'class-validator';

export class SearchParticipantsQueryDto {
  @ApiProperty({ description: 'CPF (com ou sem máscara) ou pelo menos 3 letras do nome' })
  @IsString({ message: 'Digite pelo menos 3 letras do nome ou o CPF completo' })
  @MaxLength(100, { message: 'A busca aceita até 100 caracteres' })
  q: string;
}
