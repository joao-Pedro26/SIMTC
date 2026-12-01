import 'package:flutter_test/flutter_test.dart';
import 'package:simtc/app_providers.dart';
import 'package:simtc/data/services/local/app_database.dart';

import 'support/fake_assessment_sync_service.dart';

void main() {
  group('isAssessmentQueueIdle (a atualização do app só roda com a fila ociosa)',
      () {
    test('vazia e sem envio: ociosa', () {
      expect(isAssessmentQueueIdle(FakeAssessmentSyncService()), isTrue);
    });

    test('avaliação aguardando envio ou envio no ar: ocupada', () {
      expect(
        isAssessmentQueueIdle(
            FakeAssessmentSyncService(queue: [queuedAssessment('1')])),
        isFalse,
      );
      expect(
        isAssessmentQueueIdle(FakeAssessmentSyncService(sendingIds: {'local-1'})),
        isFalse,
      );
    });

    test('avaliação recusada (error) não bloqueia', () {
      expect(
        isAssessmentQueueIdle(FakeAssessmentSyncService(queue: [
          queuedAssessment('1', status: LocalSyncStatus.error),
        ])),
        isTrue,
      );
    });

    test('reserva offline pendente também deixa a fila ocupada', () {
      expect(
        isAssessmentQueueIdle(
            FakeAssessmentSyncService(hasPendingAssignments: true)),
        isFalse,
      );
    });
  });
}
