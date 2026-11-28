import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_message.dart';
import '../models/device.dart';
import '../models/source_file.dart';
import '../models/study.dart';
import '../models/task_status.dart';
import '../models/wiki_page.dart';
import '../models/hypatia_class.dart';
import '../providers/connection_provider.dart';
import 'offline_store.dart';

final backendBaseUrlProvider = StateProvider<String>(
  (ref) => 'http://127.0.0.1:8000',
);

/// Per-launch secret the backend requires on every request (see
/// backend/app/security.py). Null when the backend was started without one.
final backendApiTokenProvider = StateProvider<String?>((ref) => null);

final apiClientProvider = Provider<ApiClient>((ref) {
  final baseUrl = ref.watch(backendBaseUrlProvider);
  final apiToken = ref.watch(backendApiTokenProvider);
  // On a phone, failed requests tell the connection layer: a 401 means the
  // pairing is gone, and an unreachable desktop may have a working address.
  if (!ref.watch(remoteClientProvider)) {
    return ApiClient(baseUrl: baseUrl, apiToken: apiToken);
  }
  final connection = ref.read(connectionProvider.notifier);
  return ApiClient(
    baseUrl: baseUrl,
    apiToken: apiToken,
    onUnauthorized: connection.reportUnauthorized,
    onUnreachable: connection.reportUnreachable,
    offlineCache: ref.watch(offlineStoreProvider),
  );
});

class ApiException implements Exception {
  ApiException({
    required this.detail,
    this.code,
    this.statusCode,
    this.userAction,
  });

  final String detail;
  final String? code;
  final int? statusCode;
  final String? userAction;

  /// No answer at all: the backend is out of reach, not refusing.
  bool get unreachable => statusCode == null;

  @override
  String toString() => 'ApiException($statusCode): $detail';
}

class ApiClient {
  ApiClient({
    required String baseUrl,
    String? apiToken,
    void Function()? onUnauthorized,
    void Function()? onUnreachable,
    OfflineStore? offlineCache,
  }) : authHeaders = Map.unmodifiable({
         if (apiToken != null && apiToken.isNotEmpty)
           'Authorization': 'Bearer $apiToken',
       }),
       _dio = Dio(
         BaseOptions(
           baseUrl: baseUrl,
           connectTimeout: const Duration(seconds: 10),
           receiveTimeout: const Duration(seconds: 30),
         ),
       ) {
    _dio.options.headers.addAll(authHeaders);
    if (onUnauthorized != null || onUnreachable != null) {
      _dio.interceptors.add(
        InterceptorsWrapper(
          onError: (e, handler) {
            if (e.response?.statusCode == 401) {
              onUnauthorized?.call();
            } else if (e.type == DioExceptionType.connectionError ||
                e.type == DioExceptionType.connectionTimeout) {
              onUnreachable?.call();
            }
            handler.next(e);
          },
        ),
      );
    }
    if (offlineCache != null) _cacheForOffline(offlineCache);
  }

  /// Keeps the last answer to each study and wiki read, and gives it back
  /// when the backend can't be reached.
  void _cacheForOffline(OfflineStore cache) {
    bool cacheable(RequestOptions options) =>
        options.method == 'GET' && isOfflineCacheable(options.uri.path);
    _dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) async {
          final data = response.data;
          if (cacheable(response.requestOptions) &&
              (data is Map || data is List)) {
            await cache.write(
              offlineCacheKey(response.requestOptions.uri),
              data,
            );
          }
          handler.next(response);
        },
        onError: (e, handler) async {
          if (e.response == null && cacheable(e.requestOptions)) {
            final saved = await cache.read(
              offlineCacheKey(e.requestOptions.uri),
            );
            if (saved != null) {
              return handler.resolve(
                Response(
                  requestOptions: e.requestOptions,
                  data: saved,
                  statusCode: 200,
                ),
              );
            }
          }
          handler.next(e);
        },
      ),
    );
  }

  /// Headers for loaders that fetch backend URLs themselves (WebSocket,
  /// video, PDF and image viewers).
  final Map<String, String> authHeaders;

  final Dio _dio;

  /// For tests that swap the transport.
  @visibleForTesting
  Dio get debugDio => _dio;

  Never _handleError(DioException e) {
    if (e.response?.data is Map<String, dynamic>) {
      final data = e.response!.data as Map<String, dynamic>;
      throw ApiException(
        detail: data['detail'] as String? ?? e.message ?? 'Unknown error',
        code: data['code'] as String?,
        statusCode: e.response?.statusCode,
        userAction: data['user_action'] as String?,
      );
    }
    throw ApiException(
      detail: e.message ?? 'Network error',
      statusCode: e.response?.statusCode,
    );
  }

  // --- Classes ---

  Future<List<HypatiaClass>> listClasses() async {
    try {
      final response = await _dio.get<List<dynamic>>('/api/classes');
      return response.data!
          .map((e) => HypatiaClass.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<HypatiaClass> createClass({
    required String name,
    String? description,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes',
        data: {'name': name, 'description': description},
      );
      return HypatiaClass.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<HypatiaClass> getClass(String classId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId',
      );
      return HypatiaClass.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<HypatiaClass> updateClass(
    String classId, {
    String? name,
    String? description,
  }) async {
    try {
      final response = await _dio.put<Map<String, dynamic>>(
        '/api/classes/$classId',
        data: {'name': name, 'description': description},
      );
      return HypatiaClass.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> deleteClass(String classId) async {
    try {
      await _dio.delete<void>('/api/classes/$classId');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Remote access and paired devices ---

  Future<RemoteAccessStatus> getRemoteAccess() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/devices/remote-access',
      );
      return RemoteAccessStatus.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<PairingCode> createPairingCode() async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/devices/pairing-code',
      );
      return PairingCode.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<Device>> listDevices() async {
    try {
      final response = await _dio.get<List<dynamic>>('/api/devices');
      return response.data!
          .map((e) => Device.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> revokeDevice(String deviceId) async {
    try {
      await _dio.delete<void>('/api/devices/$deviceId');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Files ---

  Future<List<SourceFile>> listFiles(String classId) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/files',
      );
      return response.data!
          .map((e) => SourceFile.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<Map<String, dynamic>>> uploadFiles(
    String classId,
    List<String> filePaths, {
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final formData = FormData();
    for (final path in filePaths) {
      formData.files.add(MapEntry('files', await MultipartFile.fromFile(path)));
    }
    try {
      final response = await _dio.post<List<dynamic>>(
        '/api/classes/$classId/files',
        data: formData,
        onSendProgress: onProgress,
        cancelToken: cancelToken,
      );
      return response.data!.cast<Map<String, dynamic>>();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<SourceFile> getFile(String classId, String fileId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId/files/$fileId',
      );
      return SourceFile.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> deleteFile(String classId, String fileId) async {
    try {
      await _dio.delete<void>('/api/classes/$classId/files/$fileId');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  /// Processes a failed file again (re-ingest, or convert again).
  Future<SourceFile> retryFile(String classId, String fileId) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/files/$fileId/retry',
      );
      return SourceFile.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  String getFileRawUrl(String classId, String fileId) {
    return '${_dio.options.baseUrl}/api/classes/$classId/files/$fileId/raw';
  }

  String getFileConvertedUrl(String classId, String fileId) {
    return '${_dio.options.baseUrl}/api/classes/$classId/files/$fileId/converted';
  }

  Future<Uint8List> getFileRaw(String classId, String fileId) async {
    try {
      final response = await _dio.get<List<int>>(
        '/api/classes/$classId/files/$fileId/raw',
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<String> getFileConverted(String classId, String fileId) async {
    try {
      final response = await _dio.get<String>(
        '/api/classes/$classId/files/$fileId/converted',
        options: Options(responseType: ResponseType.plain),
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Wiki ---

  Future<List<WikiPageSummary>> getWikiTree(String classId) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/wiki/tree',
      );
      return response.data!
          .map((e) => WikiPageSummary.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<String> getWikiIndex(String classId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/index',
      );
      return response.data!['content'] as String;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<WikiPage> getWikiPage(String classId, String pagePath) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/pages/$pagePath',
      );
      return WikiPage.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<WikiPage> updateWikiPage(
    String classId,
    String pagePath,
    String content,
  ) async {
    try {
      final response = await _dio.put<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/pages/$pagePath',
        data: {'content': content},
      );
      return WikiPage.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<WikiSearchResult>> searchWiki(
    String classId,
    String query, {
    String? category,
    String mode = 'hybrid',
  }) async {
    try {
      final params = <String, dynamic>{'q': query, 'mode': mode};
      if (category != null) params['category'] = category;
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/search',
        queryParameters: params,
      );
      final results = response.data!['results'] as List<dynamic>;
      return results
          .map((e) => WikiSearchResult.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Uint8List> exportWiki(String classId) async {
    try {
      final response = await _dio.post<List<int>>(
        '/api/classes/$classId/wiki/export',
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> lintWiki(String classId) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/lint',
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> rebuildWiki(
    String classId, {
    bool confirm = false,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/wiki/rebuild',
        queryParameters: {'confirm': confirm},
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Chat ---

  Future<List<ChatMessage>> getChatHistory(
    String classId, {
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/chat/history',
        queryParameters: {'limit': limit, 'offset': offset},
      );
      return response.data!
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> clearChatHistory(String classId) async {
    try {
      await _dio.delete<void>('/api/classes/$classId/chat/history');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Tasks ---

  Future<List<TaskStatus>> listTasks({String? classId}) async {
    try {
      final params = <String, dynamic>{};
      if (classId != null) params['class_id'] = classId;
      final response = await _dio.get<List<dynamic>>(
        '/api/tasks',
        queryParameters: params.isNotEmpty ? params : null,
      );
      return response.data!
          .map((e) => TaskStatus.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<TaskStatus> getTask(String taskId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/tasks/$taskId',
      );
      return TaskStatus.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> cancelTask(String taskId) async {
    try {
      await _dio.post<void>('/api/tasks/$taskId/cancel');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Study ---

  Future<List<Deck>> listDecks(String classId) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/decks',
      );
      return response.data!
          .map((e) => Deck.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<GenerationStart> generateDeck(
    String classId, {
    required StudyScope scope,
    required int count,
    required List<CardType> cardTypes,
    GenerationMethod method = GenerationMethod.heuristic,
    String? name,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/decks/generate',
        data: {
          'scope': scope.toJson(),
          'method': method.value,
          'count': count,
          'card_types': [for (final t in cardTypes) t.value],
          'name': ?name,
        },
        options: _generationOptions,
      );
      return _generationStart(response);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // Starting AI generation first probes the provider, which can be slow.
  static final _generationOptions = Options(
    receiveTimeout: const Duration(seconds: 90),
  );

  static GenerationStart _generationStart(
    Response<Map<String, dynamic>> response,
  ) {
    final data = response.data!;
    return response.statusCode == 202
        ? GenerationStart.running(data['task_id'] as String)
        : GenerationStart.done(data['id'] as String);
  }

  Future<void> deleteDeck(String classId, String deckId) async {
    try {
      await _dio.delete<void>('/api/classes/$classId/decks/$deckId');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> refreshDeck(
    String classId,
    String deckId,
  ) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/decks/$deckId/refresh',
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Uint8List> exportDeck(
    String classId,
    String deckId, {
    required String format,
  }) async {
    try {
      final response = await _dio.get<List<int>>(
        '/api/classes/$classId/decks/$deckId/export',
        queryParameters: {'format': format},
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<Flashcard>> listCards(String classId, String deckId) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/decks/$deckId/cards',
      );
      return response.data!
          .map((e) => Flashcard.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<Flashcard>> listDueCards(
    String classId,
    String deckId, {
    int limit = 20,
  }) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/decks/$deckId/due',
        queryParameters: {'limit': limit},
      );
      return response.data!
          .map((e) => Flashcard.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  /// Restores a card's schedule to before its latest review.
  Future<Flashcard> undoReview(
    String classId,
    String deckId,
    String cardId,
  ) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/decks/$deckId/cards/$cardId/review/undo',
      );
      return Flashcard.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Flashcard> reviewCard(
    String classId,
    String deckId,
    String cardId,
    ReviewRating rating, {
    String? clientReviewId,
    DateTime? reviewedAt,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/decks/$deckId/cards/$cardId/review',
        data: {
          'rating': rating.name,
          'client_review_id': ?clientReviewId,
          'reviewed_at': ?reviewedAt?.toUtc().toIso8601String(),
        },
      );
      return Flashcard.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Flashcard> updateCard(
    String classId,
    String deckId,
    String cardId, {
    String? front,
    String? back,
    bool acknowledgeChanges = false,
  }) async {
    try {
      final response = await _dio.patch<Map<String, dynamic>>(
        '/api/classes/$classId/decks/$deckId/cards/$cardId',
        data: {
          'front': ?front,
          'back': ?back,
          'acknowledge_changes': acknowledgeChanges,
        },
      );
      return Flashcard.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> deleteCard(String classId, String deckId, String cardId) async {
    try {
      await _dio.delete<void>(
        '/api/classes/$classId/decks/$deckId/cards/$cardId',
      );
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<QuizSummary>> listQuizzes(String classId) async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/classes/$classId/quizzes',
      );
      return response.data!
          .map((e) => QuizSummary.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<GenerationStart> generateQuiz(
    String classId, {
    required StudyScope scope,
    required int count,
    required List<QuestionType> questionTypes,
    GenerationMethod method = GenerationMethod.heuristic,
    bool aiGrading = true,
    String? name,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/quizzes/generate',
        data: {
          'scope': scope.toJson(),
          'method': method.value,
          'count': count,
          'question_types': [for (final t in questionTypes) t.value],
          'ai_grading': aiGrading,
          'name': ?name,
        },
        options: _generationOptions,
      );
      return _generationStart(response);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  /// With [includeAnswers], each question carries its answer key, for
  /// grading on the phone while the desktop is out of reach.
  Future<Quiz> getQuiz(
    String classId,
    String quizId, {
    bool includeAnswers = false,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/classes/$classId/quizzes/$quizId',
        queryParameters: includeAnswers ? {'include_answers': true} : null,
      );
      return Quiz.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<void> deleteQuiz(String classId, String quizId) async {
    try {
      await _dio.delete<void>('/api/classes/$classId/quizzes/$quizId');
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<QuizAttempt> submitQuizAttempt(
    String classId,
    String quizId,
    Map<String, Map<String, dynamic>> answers, {
    String? clientAttemptId,
    DateTime? submittedAt,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/$classId/quizzes/$quizId/attempts',
        data: {
          'answers': answers,
          'client_attempt_id': ?clientAttemptId,
          'submitted_at': ?submittedAt?.toUtc().toIso8601String(),
        },
        // Short answers are graded by the LLM before the response returns.
        options: Options(receiveTimeout: const Duration(seconds: 150)),
      );
      return QuizAttempt.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<QuizAttempt> selfGradeAttempt(
    String classId,
    String quizId,
    String attemptId,
    Map<String, bool> grades,
  ) async {
    try {
      final response = await _dio.patch<Map<String, dynamic>>(
        '/api/classes/$classId/quizzes/$quizId/attempts/$attemptId',
        data: {'grades': grades},
      );
      return QuizAttempt.fromJson(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Backup / Import ---

  Future<Uint8List> exportClassBackup(String classId) async {
    try {
      final response = await _dio.post<List<int>>(
        '/api/classes/$classId/backup',
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(response.data!);
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> importClassBackup(
    String filePath, {
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final fileName = filePath.split(RegExp(r'[/\\]')).last;
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath, filename: fileName),
    });
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/classes/import',
        data: formData,
        onSendProgress: onProgress,
        cancelToken: cancelToken,
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- Settings ---

  Future<Map<String, dynamic>> getSettings() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>('/api/settings');
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> updateSettings({
    String? llmProvider,
    String? llmModel,
    double? llmTemperature,
    int? llmMaxTokens,
    String? anthropicApiKey,
    String? openaiApiKey,
    String? githubToken,
    String? ollamaBaseUrl,
    String? whisperModelSize,
    String? whisperDevice,
  }) async {
    try {
      final body = <String, dynamic>{};
      if (llmProvider != null) body['llm_provider'] = llmProvider;
      if (llmModel != null) body['llm_model'] = llmModel;
      if (llmTemperature != null) body['llm_temperature'] = llmTemperature;
      if (llmMaxTokens != null) body['llm_max_tokens'] = llmMaxTokens;
      if (anthropicApiKey != null) body['anthropic_api_key'] = anthropicApiKey;
      if (openaiApiKey != null) body['openai_api_key'] = openaiApiKey;
      if (githubToken != null) body['github_token'] = githubToken;
      if (ollamaBaseUrl != null) body['ollama_base_url'] = ollamaBaseUrl;
      if (whisperModelSize != null) {
        body['whisper_model_size'] = whisperModelSize;
      }
      if (whisperDevice != null) body['whisper_device'] = whisperDevice;
      final response = await _dio.put<Map<String, dynamic>>(
        '/api/settings',
        data: body,
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<List<String>> getOllamaModels() async {
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/settings/ollama-models',
      );
      return response.data!.cast<String>();
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  /// Omitted fields fall back to the saved settings on the backend.
  Future<({bool valid, String? error})> testConnection(
    String provider, {
    String? apiKey,
    String? model,
    String? ollamaBaseUrl,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/settings/validate-key',
        data: {
          'provider': provider,
          'api_key': ?apiKey,
          'model': ?model,
          'ollama_base_url': ?ollamaBaseUrl,
        },
        // Local models may need to load before the first reply.
        options: Options(receiveTimeout: const Duration(seconds: 150)),
      );
      final data = response.data!;
      return (
        valid: data['valid'] as bool? ?? false,
        error: data['error'] as String?,
      );
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getUsage() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/settings/usage',
      );
      return response.data!;
    } on DioException catch (e) {
      _handleError(e);
    }
  }

  // --- WebSocket URL helper ---

  String getChatWebSocketUrl(String classId) {
    final base = _dio.options.baseUrl
        .replaceFirst('http://', 'ws://')
        .replaceFirst('https://', 'wss://');
    return '$base/api/classes/$classId/chat';
  }
}
