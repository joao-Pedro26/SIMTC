import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simtc/data/services/api/api_client.dart';
import 'package:simtc/data/services/api/api_exception.dart';

/// Resposta programada para o adaptador falso.
class _Reply {
  const _Reply(
    this.statusCode, [
    this.body = const <String, dynamic>{},
    this.delay = Duration.zero,
  ]) : networkError = null;

  /// A requisição falha sem chegar a ter resposta (sem rede, tempo esgotado).
  const _Reply.network(DioExceptionType this.networkError)
      : statusCode = 0,
        body = const <String, dynamic>{},
        delay = Duration.zero;

  final int statusCode;
  final Map<String, dynamic> body;
  final DioExceptionType? networkError;

  /// Quanto a resposta demora a chegar.
  final Duration delay;
}

/// Corpo JSON pronto, no formato que o Dio espera do adaptador.
ResponseBody _json(int statusCode, Map<String, dynamic> body) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

/// Adaptador que responde sem rede: cada requisição consome a próxima resposta
/// da fila e fica registrada para inspeção no teste.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.replies);

  final List<_Reply> replies;
  final List<RequestOptions> requests = [];
  DioExceptionType? throwNetworkError;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);

    if (throwNetworkError != null) {
      throw DioException(requestOptions: options, type: throwNetworkError!);
    }

    final reply = replies.removeAt(0);
    await Future<void>.delayed(reply.delay);
    if (reply.networkError != null) {
      throw DioException(requestOptions: options, type: reply.networkError!);
    }
    return _json(reply.statusCode, reply.body);
  }

  @override
  void close({bool force = false}) {}
}

/// Adaptador que decide a resposta pela rota e pelo token, não por uma fila:
/// os testes de concorrência disparam requisições ao mesmo tempo e a ordem em
/// que elas chegam aqui não é garantida.
///
/// Regra: quem chega com o token `expirado` leva 401; a rota de refresh devolve
/// um token novo. O atraso do refresh garante que o segundo 401 chegue com a
/// renovação ainda em andamento — que é exatamente o caso sob teste.
class _RoutedAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  Duration refreshDelay = const Duration(milliseconds: 50);

  int get refreshCount =>
      requests.where((r) => r.path == ApiClient.refreshPath).length;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);

    if (options.path == ApiClient.refreshPath) {
      final geracao = refreshCount;
      await Future<void>.delayed(refreshDelay);
      return _json(200, {
        'accessToken': 'token-renovado-$geracao',
        'refreshToken': 'refresh-renovado-$geracao',
      });
    }

    if (options.headers['Authorization'] == 'Bearer expirado') {
      return _json(401, {'message': 'Unauthorized'});
    }
    return _json(200, {'ok': true});
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakeAdapter adapter;
  late _RoutedAdapter routed;
  late List<String> renewedTokens;
  late int sessionExpiredCalls;
  String? accessToken;
  String? refreshToken;

  ApiClient buildClientWith(HttpClientAdapter httpAdapter) {
    renewedTokens = [];
    sessionExpiredCalls = 0;
    final dio = Dio()..httpClientAdapter = httpAdapter;

    return ApiClient(
      baseUrl: 'http://localhost:3001/api',
      dio: dio,
      readAccessToken: () async => accessToken,
      readRefreshToken: () async => refreshToken,
      onTokensRenewed: (access, refresh) async {
        accessToken = access;
        refreshToken = refresh;
        renewedTokens.add(access);
      },
      onSessionExpired: () async => sessionExpiredCalls++,
    );
  }

  ApiClient buildClient(List<_Reply> replies) {
    adapter = _FakeAdapter(replies);
    return buildClientWith(adapter);
  }

  ApiClient buildRoutedClient() {
    routed = _RoutedAdapter();
    return buildClientWith(routed);
  }

  setUp(() {
    accessToken = 'token-velho';
    refreshToken = 'refresh-1';
  });

  test('envia o access token no cabeçalho Authorization', () async {
    final client = buildClient([const _Reply(200, {'ok': true})]);

    await client.get<Map<String, dynamic>>('/training-sessions');

    expect(adapter.requests.single.headers['Authorization'], 'Bearer token-velho');
  });

  test('em 401, renova o token e repete a requisição uma vez', () async {
    final client = buildClient([
      const _Reply(401, {'message': 'Unauthorized'}),
      const _Reply(200, {'accessToken': 'token-novo', 'refreshToken': 'refresh-2'}),
      const _Reply(200, {'data': []}),
    ]);

    final response = await client.get<Map<String, dynamic>>('/training-sessions');

    expect(response.statusCode, 200);
    expect(renewedTokens, ['token-novo']);
    expect(adapter.requests.map((r) => r.path).toList(),
        ['/training-sessions', '/auth/refresh', '/training-sessions']);
    expect(adapter.requests.last.headers['Authorization'], 'Bearer token-novo');
    expect(sessionExpiredCalls, 0);
  });

  test('sem refresh token, avisa que a sessão expirou e propaga o 401', () async {
    refreshToken = null;
    final client = buildClient([const _Reply(401, {'message': 'Unauthorized'})]);

    await expectLater(
      client.get<Map<String, dynamic>>('/auth/me'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
    );
    expect(sessionExpiredCalls, 1);
  });

  test('se o refresh também falhar, não repete a requisição original', () async {
    final client = buildClient([
      const _Reply(401, {'message': 'Unauthorized'}),
      const _Reply(401, {'message': 'Refresh token inválido ou expirado'}),
    ]);

    await expectLater(
      client.get<Map<String, dynamic>>('/training-sessions'),
      throwsA(isA<ApiException>()),
    );
    expect(sessionExpiredCalls, 1);
    expect(adapter.requests, hasLength(2));
  });

  test(
      'a renovação que termina depois de a sessão acabar (o "Sair" no meio '
      'dela, ou outro login) não grava os tokens de volta', () async {
    final client = buildRoutedClient();
    accessToken = 'expirado';

    final request = client.get<Map<String, dynamic>>('/training-sessions');
    // O refresh está no ar (o adaptador o segura por 50 ms): a sessão acaba.
    await Future<void>.delayed(const Duration(milliseconds: 10));
    accessToken = null;
    refreshToken = null;

    await expectLater(
      request,
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
    );
    expect(renewedTokens, isEmpty);
    expect(accessToken, isNull);
    expect(refreshToken, isNull);
    expect(sessionExpiredCalls, 0);
  });

  group('a recusa da renovação que chega depois de um login novo (Fase 8D)', () {
    /// O 401 da chamada e a resposta da renovação, que demora 50 ms: no
    /// meio dela, outra pessoa entra no aparelho.
    Future<void> loginDuringRefresh(_Reply refreshReply) async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        refreshReply,
      ]);

      final request = client.get<Map<String, dynamic>>('/training-sessions');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      accessToken = 'token-de-quem-entrou';
      refreshToken = 'refresh-de-quem-entrou';

      await expectLater(
        request,
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
    }

    test('um 4xx do token antigo não derruba a sessão nova', () async {
      await loginDuringRefresh(const _Reply(
        401,
        {'message': 'Refresh token inválido ou expirado'},
        Duration(milliseconds: 50),
      ));

      expect(sessionExpiredCalls, 0);
      expect(accessToken, 'token-de-quem-entrou');
      expect(refreshToken, 'refresh-de-quem-entrou');
    });

    test('nem a resposta sem tokens', () async {
      await loginDuringRefresh(
        const _Reply(200, <String, dynamic>{}, Duration(milliseconds: 50)),
      );

      expect(sessionExpiredCalls, 0);
      expect(refreshToken, 'refresh-de-quem-entrou');
    });

    test('a mesma recusa, sem login no meio, encerra a sessão', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply(200, <String, dynamic>{}),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(isA<ApiException>()),
      );
      expect(sessionExpiredCalls, 1);
    });
  });

  group('renovação sem resposta do servidor mantém a sessão', () {
    test(
        'sem rede na renovação, a chamada falha como falta de conexão e a '
        'sessão continua', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply.network(DioExceptionType.connectionError),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isNetworkError, 'isNetworkError', isTrue)
              .having((e) => e.statusCode, 'statusCode', isNull),
        ),
      );
      expect(sessionExpiredCalls, 0);
      expect(renewedTokens, isEmpty);
      expect(adapter.requests.map((r) => r.path).toList(),
          ['/training-sessions', '/auth/refresh'],
          reason: 'sem token novo, a chamada original não é repetida');
    });

    test('tempo esgotado na renovação também mantém a sessão', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply.network(DioExceptionType.receiveTimeout),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(isA<ApiException>()
            .having((e) => e.isNetworkError, 'isNetworkError', isTrue)),
      );
      expect(sessionExpiredCalls, 0);
    });

    test(
        'servidor fora do ar (5xx) na renovação mantém a sessão e mostra o '
        'erro do servidor', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply(503, {'message': 'Service Unavailable'}),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
      expect(sessionExpiredCalls, 0);
    });

    test('qualquer 4xx na renovação encerra a sessão, não só o 401', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply(403, {'message': 'Forbidden'}),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(sessionExpiredCalls, 1);
    });

    test(
        'depois de uma renovação que falhou sem rede, a próxima chamada tenta '
        'renovar de novo', () async {
      final client = buildClient([
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply.network(DioExceptionType.connectionError),
        const _Reply(401, {'message': 'Unauthorized'}),
        const _Reply(200, {'accessToken': 'token-novo', 'refreshToken': 'refresh-2'}),
        const _Reply(200, {'ok': true}),
      ]);

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(isA<ApiException>()),
      );
      final response = await client.get<Map<String, dynamic>>('/training-sessions');

      expect(response.statusCode, 200);
      expect(renewedTokens, ['token-novo']);
      expect(sessionExpiredCalls, 0);
    });
  });

  test('a rota de refresh não leva Authorization', () async {
    final client = buildClient([
      const _Reply(401, {'message': 'Unauthorized'}),
      const _Reply(200, {'accessToken': 'token-novo', 'refreshToken': 'refresh-2'}),
      const _Reply(200, {'data': []}),
    ]);

    await client.get<Map<String, dynamic>>('/training-sessions');

    final refreshRequest =
        adapter.requests.firstWhere((r) => r.path == ApiClient.refreshPath);
    expect(refreshRequest.headers.containsKey('Authorization'), isFalse);
  });

  test('traduz a mensagem de erro do backend', () async {
    final client = buildClient([
      const _Reply(409, {
        'message': 'Participantes aprovados não podem ser reavaliados',
        'error': 'Conflict',
        'statusCode': 409,
      }),
    ]);

    await expectLater(
      client.post<Map<String, dynamic>>('/practical-assessments/assign'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 409)
            .having((e) => e.message, 'message',
                'Participantes aprovados não podem ser reavaliados'),
      ),
    );
  });

  test('junta as mensagens de validação do NestJS', () async {
    final client = buildClient([
      const _Reply(400, {
        'message': ['email must be an email', 'password should not be empty'],
        'statusCode': 400,
      }),
    ]);

    await expectLater(
      client.post<Map<String, dynamic>>('/auth/login'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message',
          'email must be an email\npassword should not be empty')),
    );
  });

  test('erro de rede vira ApiException marcada como falta de conexão', () async {
    final client = buildClient([]);
    adapter.throwNetworkError = DioExceptionType.connectionError;

    await expectLater(
      client.get<Map<String, dynamic>>('/training-sessions'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.isNetworkError, 'isNetworkError', isTrue)
            .having((e) => e.isTimeout, 'isTimeout', isFalse)
            .having((e) => e.statusCode, 'statusCode', isNull),
      ),
    );
  });

  test('tempo esgotado é falta de conexão com motivo próprio', () async {
    for (final type in [
      DioExceptionType.connectionTimeout,
      DioExceptionType.sendTimeout,
      DioExceptionType.receiveTimeout,
    ]) {
      final client = buildClient([]);
      adapter.throwNetworkError = type;

      await expectLater(
        client.get<Map<String, dynamic>>('/training-sessions'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isNetworkError, 'isNetworkError', isTrue)
              .having((e) => e.isTimeout, 'isTimeout', isTrue),
        ),
        reason: '$type',
      );
    }
  });

  test('dois 401 simultâneos compartilham uma única renovação', () async {
    accessToken = 'expirado';
    final client = buildRoutedClient();

    // As duas requisições partem antes de qualquer await: as duas levam o token
    // expirado e as duas recebem 401.
    final respostas = await Future.wait([
      client.get<Map<String, dynamic>>('/training-sessions'),
      client.get<Map<String, dynamic>>('/participants'),
    ]);

    expect(respostas.map((r) => r.statusCode).toList(), [200, 200]);
    expect(routed.refreshCount, 1);
    expect(renewedTokens, hasLength(1));
    expect(sessionExpiredCalls, 0);
  });

  test('terminada a renovação, um 401 novo dispara outra', () async {
    accessToken = 'expirado';
    final client = buildRoutedClient();

    await client.get<Map<String, dynamic>>('/training-sessions');
    expect(routed.refreshCount, 1);

    // O token renovado também expira: a próxima requisição tem de renovar de
    // novo. Se a renovação em andamento não tivesse sido liberada ao terminar,
    // este 401 esperaria por uma chamada já concluída, repetiria a requisição
    // com o token velho e falharia.
    accessToken = 'expirado';
    final resposta = await client.get<Map<String, dynamic>>('/participants');

    expect(resposta.statusCode, 200);
    expect(routed.refreshCount, 2);
    expect(sessionExpiredCalls, 0);
  });

  test('o code do corpo de uma recusa chega na ApiException', () async {
    final client = buildClient([
      const _Reply(409, {
        'statusCode': 409,
        'message': 'A avaliação mudou',
        'code': 'REVISION_CONFLICT',
      }),
    ]);

    await expectLater(
      client.post<Map<String, dynamic>>('/practical-assessments/pa-1/edit'),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'statusCode', 409)
          .having((e) => e.code, 'code', 'REVISION_CONFLICT')),
    );
  });

  test('sem code no corpo, o code é nulo', () async {
    final client = buildClient([const _Reply(409, {'message': 'Conflito'})]);

    await expectLater(
      client.post<Map<String, dynamic>>('/x'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', isNull)),
    );
  });
}
