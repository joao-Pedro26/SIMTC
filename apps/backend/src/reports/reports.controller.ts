import { Body, Controller, Get, Param, Post, Query, UseGuards } from '@nestjs/common';
import { ApiTags, ApiBearerAuth, ApiOperation } from '@nestjs/swagger';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import { RolesGuard } from '../auth/guards/roles.guard';
import { Roles } from '../auth/decorators/roles.decorator';
import { CurrentUser } from '../auth/decorators/current-user.decorator';
import { ReportsService } from './reports.service';
import { GenerateAttendanceListDto } from './dto/generate-attendance-list.dto';
import { SearchParticipantsQueryDto } from './dto/search-participants-query.dto';
import { JwtPayload, UserRole } from '@simtc/shared-types';

@ApiTags('reports')
@ApiBearerAuth()
@UseGuards(JwtAuthGuard)
@Controller('reports')
export class ReportsController {
  constructor(private readonly service: ReportsService) {}

  @Get('training-sessions')
  getAll(@CurrentUser() user: JwtPayload) {
    return this.service.getTrainingSessions(user);
  }

  @Get('training-sessions/:id')
  getSession(@Param('id') id: string, @CurrentUser() user: JwtPayload) {
    return this.service.getSessionReport(id, user);
  }

  @Post('training-sessions/:id/attendance-list')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN)
  @ApiOperation({ summary: 'Gera a lista de presença em PDF só com os presentes marcados' })
  generateAttendanceList(@Param('id') id: string, @Body() dto: GenerateAttendanceListDto) {
    return this.service.generateAttendanceList(id, dto);
  }

  @Get('training-sessions/:id/attendance-list/download-url')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN, UserRole.CLIENT)
  @ApiOperation({ summary: 'URL assinada para baixar a lista de presença' })
  getAttendanceListDownloadUrl(@Param('id') id: string, @CurrentUser() user: JwtPayload) {
    return this.service.getAttendanceListDownloadUrl(id, user);
  }

  @Get('participants/search')
  @UseGuards(RolesGuard)
  @Roles(UserRole.ADMIN)
  @ApiOperation({ summary: 'Busca treinando por CPF ou nome, com os treinamentos dele' })
  searchParticipants(@Query() query: SearchParticipantsQueryDto) {
    return this.service.searchParticipants(query.q);
  }

  @Get('companies/:id/history')
  getCompanyHistory(@Param('id') companyId: string, @CurrentUser() user: JwtPayload) {
    return this.service.getCompanyHistory(companyId, user);
  }
}
