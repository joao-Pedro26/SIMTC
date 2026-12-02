import { Body, Controller, Get, Param, Patch, Post, UseGuards } from '@nestjs/common';
import { ApiTags, ApiOperation, ApiBearerAuth } from '@nestjs/swagger';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import { RolesGuard } from '../auth/guards/roles.guard';
import { Roles } from '../auth/decorators/roles.decorator';
import { CurrentUser } from '../auth/decorators/current-user.decorator';
import { JwtPayload, SyncPracticalAssessmentDto, UserRole } from '@simtc/shared-types';
import { PracticalAssessmentsService } from './practical-assessments.service';
import { AssignOfflineDto } from './dto/assign-offline.dto';
import { EditAssessmentDto } from './dto/edit-assessment.dto';
import { AssignParticipantsDto } from './dto/assign-participants.dto';
import { UpdateAssessmentTimesDto } from './dto/update-assessment-times.dto';

@ApiTags('practical-assessments')
@ApiBearerAuth()
@UseGuards(JwtAuthGuard)
@Controller('practical-assessments')
export class PracticalAssessmentsController {
  constructor(private readonly service: PracticalAssessmentsService) {}

  @Post('assign')
  @ApiOperation({ summary: 'Atribui participantes ao consultor/admin logado para avaliação' })
  assign(@Body() dto: AssignParticipantsDto, @CurrentUser() user: JwtPayload) {
    // Passa consultantId do JWT (se existir) + userId como fallback para admins
    return this.service.assignParticipants(dto, user.consultantId, user.sub);
  }

  // Endpoint próprio, e não um campo novo no `assign`: o `ValidationPipe`
  // recusa campo desconhecido, e o `assign` continua igual para o web e para
  // o app já instalado (01/12/2026).
  @Post('assign-offline')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN, UserRole.CONSULTANT)
  @ApiOperation({ summary: 'Confirma atribuições feitas pelo app sem internet (lote, resposta item a item)' })
  assignOffline(@Body() dto: AssignOfflineDto, @CurrentUser() user: JwtPayload) {
    return this.service.assignOffline(dto, user.consultantId, user.sub);
  }

  @Post('unassign')
  @ApiOperation({ summary: 'Libera participantes em avaliação (voltam ao status anterior) — o consultor, os dele; o ADMIN, os de qualquer consultor' })
  unassign(@Body() dto: AssignParticipantsDto, @CurrentUser() user: JwtPayload) {
    return this.service.unassignParticipants(dto, user.consultantId, user.sub, user.role);
  }

  @Post('sync')
  @ApiOperation({ summary: 'Salva avaliações (web ou sync offline do mobile)' })
  sync(@Body() dtos: SyncPracticalAssessmentDto[], @CurrentUser() user: JwtPayload) {
    // No web, o consultantId sempre vem do JWT para evitar impersonação
    return this.service.syncFromMobile(dtos, user.consultantId, user.sub);
  }

  // As leituras devolvem notas e infrações: só ADMIN e CONSULTANT, e não um
  // CLIENT de outra empresa (Fase 8D-1 do app mobile).
  @Get('by-participant/:trainingParticipantId')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN, UserRole.CONSULTANT)
  @ApiOperation({ summary: 'Retorna avaliação existente do participante, ou null' })
  findByParticipant(@Param('trainingParticipantId') trainingParticipantId: string) {
    return this.service.findByParticipant(trainingParticipantId);
  }

  @Get(':id')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN, UserRole.CONSULTANT)
  findOne(@Param('id') id: string) {
    return this.service.findOne(id);
  }

  // Endpoint próprio: o `sync` exige a reserva do participante, que a avaliação
  // concluída já não tem (01/12/2026).
  @Post(':id/edit')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN, UserRole.CONSULTANT)
  @ApiOperation({
    summary:
      'Corrige as faltas (e, opcionalmente, o horário) de uma avaliação concluída (quem avaliou ou ADMIN); recalcula a nota e apaga o relatório e o certificado gerados',
  })
  edit(@Param('id') id: string, @Body() dto: EditAssessmentDto, @CurrentUser() user: JwtPayload) {
    return this.service.editAssessment(id, dto, user.consultantId, user.sub, user.role);
  }

  @Patch(':id/times')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN)
  @ApiOperation({ summary: 'Corrige data, hora de início e de término de uma avaliação salva (ADMIN); sobe a revision' })
  updateTimes(@Param('id') id: string, @Body() dto: UpdateAssessmentTimesDto) {
    return this.service.updateTimes(id, dto);
  }
}
