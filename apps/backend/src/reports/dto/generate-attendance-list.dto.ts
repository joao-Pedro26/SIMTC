import { ApiProperty } from '@nestjs/swagger';
import { Transform } from 'class-transformer';
import { ArrayMaxSize, ArrayMinSize, IsArray, IsString, MaxLength } from 'class-validator';

export class GenerateAttendanceListDto {
  @ApiProperty({ type: [String], description: 'Conteúdo abordado: até 40 itens de até 300 caracteres' })
  @IsArray({ message: 'Os itens abordados devem ser uma lista' })
  // Apara cada texto e descarta os vazios; valor que não é texto passa intacto
  // para o validador recusar.
  @Transform(({ value }) =>
    Array.isArray(value)
      ? value
          .map((item) => (typeof item === 'string' ? item.trim() : item))
          .filter((item) => item !== '')
      : value,
  )
  @ArrayMaxSize(40, { message: 'A lista aceita no máximo 40 itens abordados' })
  @IsString({ each: true, message: 'Cada item abordado deve ser um texto' })
  @MaxLength(300, { each: true, message: 'Cada item abordado pode ter até 300 caracteres' })
  items: string[];

  @ApiProperty({ type: [String], description: 'Ids dos TrainingParticipant presentes' })
  @IsArray({ message: 'Os presentes devem ser uma lista' })
  @ArrayMinSize(1, { message: 'Marque pelo menos um participante presente' })
  @ArrayMaxSize(500, { message: 'A lista aceita no máximo 500 presentes' })
  @IsString({ each: true, message: 'Participante inválido' })
  trainingParticipantIds: string[];
}
