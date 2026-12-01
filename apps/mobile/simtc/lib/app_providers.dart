import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'config/app_config.dart';
import 'data/repositories/assessment_catalog_repository.dart';
import 'data/repositories/assessment_repository.dart';
import 'data/repositories/auth_repository.dart';
import 'data/repositories/participant_repository.dart';
import 'data/repositories/session_consultant_repository.dart';
import 'data/repositories/session_repository.dart';
import 'data/services/api/api_client.dart';
import 'data/services/app_update_service.dart';
import 'data/services/assessment_sync_service.dart';
import 'data/services/auth_session.dart';
import 'data/services/connectivity_service.dart';
import 'data/services/device_data_service.dart';
import 'data/services/ibge_city_service.dart';
import 'data/services/local/app_database.dart';
import 'data/services/local/token_storage.dart';
import 'ui/update/update_viewmodel.dart';

/// A atualização do app só roda com a fila ociosa: nada sendo enviado, nenhuma
/// avaliação aguardando envio e nenhuma reserva offline pendente. Itens
/// recusados (avaliação `error`, reserva `refused`) não bloqueiam.
bool isAssessmentQueueIdle(AssessmentSyncService sync) =>
    !sync.isSending &&
    !sync.hasPendingAssignments &&
    !sync.queue.any((item) => item.syncStatus == LocalSyncStatus.pendingSync);

/// Dependências vivas do app, criadas uma única vez na abertura.
///
/// O `ApiClient` recebe do `AuthSession` as funções de leitura e gravação de
/// token; o `AuthRepository` recebe os dois. Assim o cliente HTTP não conhece o
/// repositório e não há ciclo entre eles.
class AppDependencies {
  AppDependencies._({
    required this.database,
    required this.tokenStorage,
    required this.session,
    required this.apiClient,
    required this.authRepository,
    required this.sessionRepository,
    required this.participantRepository,
    required this.sessionConsultantRepository,
    required this.catalogRepository,
    required this.assessmentRepository,
    required this.connectivityService,
    required this.assessmentSyncService,
    required this.deviceDataService,
    required this.ibgeCityService,
    required this.updateViewModel,
  });

  factory AppDependencies.create({required AppDatabase database}) {
    final tokenStorage = TokenStorage();
    final session = AuthSession(tokenStorage);
    late final AuthRepository authRepository;

    final apiClient = ApiClient(
      baseUrl: AppConfig.apiBaseUrl,
      readAccessToken: session.readAccessToken,
      readRefreshToken: session.readRefreshToken,
      onTokensRenewed: session.updateTokens,
      onSessionExpired: () async {
        await session.expire();
        await authRepository.handleSessionExpired();
      },
    );

    authRepository = AuthRepository(
      apiClient: apiClient,
      session: session,
      clearLocalCache: database.clearSessionsCache,
    );
    final sessionRepository = SessionRepository(
      apiClient: apiClient,
      database: database,
    );
    final participantRepository = ParticipantRepository(
      apiClient: apiClient,
      database: database,
      currentUserId: () => authRepository.currentUser?.id,
    );
    final sessionConsultantRepository = SessionConsultantRepository(
      apiClient: apiClient,
      database: database,
      onSessionChanged: participantRepository.markSessionChanged,
    );
    final catalogRepository = AssessmentCatalogRepository(
      apiClient: apiClient,
      database: database,
    );
    final assessmentRepository = AssessmentRepository(
      database: database,
      fetchRemoteAssessment: participantRepository.fetchAssessment,
    );
    final connectivityService = ConnectivityService();
    final assessmentSyncService = AssessmentSyncService(
      apiClient: apiClient,
      assessments: assessmentRepository,
      participants: participantRepository,
      connectivity: connectivityService,
      authChanges: authRepository,
      currentUserId: () => authRepository.currentUser?.id,
    );
    // O envio só começa depois da primeira leitura da conexão: antes dela o
    // app acha que está online (o padrão), e abrir sem sinal marcaria a fila
    // com erro em vez de deixá-la "Na fila".
    unawaited(
      connectivityService.initialize().whenComplete(assessmentSyncService.start),
    );

    // Atualização do app dentro do próprio app. A checagem automática fica
    // desligada em debug (o `flutter run` e os testes não baixam nada); a
    // manual, no Perfil, funciona sempre.
    final updateViewModel = UpdateViewModel(
      service: AppUpdateService(manifestUrl: AppConfig.updateManifestUrl),
      isOnline: () => connectivityService.isOnline,
      // A atualização só roda com a fila ociosa ([isAssessmentQueueIdle]).
      isQueueIdle: () => isAssessmentQueueIdle(assessmentSyncService),
      queueChanges: assessmentSyncService,
      connectivityChanges: connectivityService,
      enabled: !kDebugMode || AppConfig.checkUpdatesInDebug,
    );

    return AppDependencies._(
      database: database,
      tokenStorage: tokenStorage,
      session: session,
      apiClient: apiClient,
      authRepository: authRepository,
      sessionRepository: sessionRepository,
      participantRepository: participantRepository,
      sessionConsultantRepository: sessionConsultantRepository,
      catalogRepository: catalogRepository,
      assessmentRepository: assessmentRepository,
      connectivityService: connectivityService,
      assessmentSyncService: assessmentSyncService,
      deviceDataService: DeviceDataService(
        database: database,
        storage: tokenStorage,
      ),
      ibgeCityService: IbgeCityService(),
      updateViewModel: updateViewModel,
    );
  }

  final AppDatabase database;
  final TokenStorage tokenStorage;
  final AuthSession session;
  final ApiClient apiClient;
  final AuthRepository authRepository;
  final SessionRepository sessionRepository;
  final ParticipantRepository participantRepository;
  final SessionConsultantRepository sessionConsultantRepository;
  final AssessmentCatalogRepository catalogRepository;
  final AssessmentRepository assessmentRepository;
  final ConnectivityService connectivityService;
  final AssessmentSyncService assessmentSyncService;
  final DeviceDataService deviceDataService;
  final IbgeCityService ibgeCityService;
  final UpdateViewModel updateViewModel;

  /// Providers na ordem de dependência, para o `MultiProvider` do app.
  ///
  /// Todos entram por `.value` porque quem cria é esta classe — e é ela quem
  /// libera os recursos em `dispose()`.
  List<SingleChildWidget> get providers => [
        Provider<AppDatabase>.value(value: database),
        Provider<TokenStorage>.value(value: tokenStorage),
        Provider<AuthSession>.value(value: session),
        Provider<ApiClient>.value(value: apiClient),
        ChangeNotifierProvider<AuthRepository>.value(value: authRepository),
        Provider<SessionRepository>.value(value: sessionRepository),
        Provider<ParticipantRepository>.value(value: participantRepository),
        Provider<SessionConsultantRepository>.value(
          value: sessionConsultantRepository,
        ),
        Provider<AssessmentCatalogRepository>.value(value: catalogRepository),
        Provider<AssessmentRepository>.value(value: assessmentRepository),
        ChangeNotifierProvider<ConnectivityService>.value(
          value: connectivityService,
        ),
        ChangeNotifierProvider<AssessmentSyncService>.value(
          value: assessmentSyncService,
        ),
        Provider<DeviceDataService>.value(value: deviceDataService),
        Provider<IbgeCityService>.value(value: ibgeCityService),
        ChangeNotifierProvider<UpdateViewModel>.value(value: updateViewModel),
      ];

  void dispose() {
    updateViewModel.dispose();
    assessmentSyncService.dispose();
    connectivityService.dispose();
    authRepository.dispose();
    session.dispose();
  }
}
