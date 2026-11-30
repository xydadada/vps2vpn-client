import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/print.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('compactError compacts DioException to type and status code', () {
    final error = DioException(
      requestOptions: RequestOptions(path: '/'),
      type: DioExceptionType.badResponse,
      response: Response(
        requestOptions: RequestOptions(path: '/'),
        statusCode: 403,
      ),
    );
    expect(compactError(error), 'DioException(badResponse, HTTP 403)');
  });

  test('compactError omits the status code when the response is missing', () {
    final error = DioException(
      requestOptions: RequestOptions(path: '/'),
      type: DioExceptionType.connectionError,
    );
    expect(compactError(error), 'DioException(connectionError)');
  });

  test('compactError keeps the parse reason, not the parsed text', () {
    const damaged = '{"password":"test-secret" trailing}';
    late FormatException error;
    try {
      jsonDecode(damaged);
    } on FormatException catch (e) {
      error = e;
    }
    expect(error.toString(), contains('test-secret'));
    expect(compactError(error), startsWith('FormatException('));
    expect(compactError(error), isNot(contains('test-secret')));
  });

  test('compactError keeps other exception messages', () {
    expect(compactError(StateError('boom')), contains('boom'));
  });

  test('diagnostics omit arbitrary exception messages and source data', () {
    for (final error in <Object>[
      const FormatException('REDACTED_MESSAGE', 'REDACTED_SOURCE'),
      const FileSystemException('REDACTED_MESSAGE', 'REDACTED_PATH'),
      StateError('REDACTED_MESSAGE'),
      _UnprintableError(),
    ]) {
      final text = diagnosticError(error);
      expect(text, contains('${error.runtimeType}'));
      expect(text, isNot(contains('REDACTED')));
    }
  });

  test('diagnostics keep Dio type and status without request data', () {
    final options = RequestOptions(
      path: 'https://example.com/REDACTED_PATH?token=REDACTED_QUERY',
    );
    final error = DioException(
      requestOptions: options,
      message: 'REDACTED_MESSAGE',
      type: DioExceptionType.badResponse,
      response: Response(
        requestOptions: options,
        statusCode: 404,
        data: 'REDACTED_BODY',
      ),
    );
    expect(diagnosticError(error), 'DioException(badResponse, HTTP 404)');
  });
}

class _UnprintableError implements Exception {
  @override
  String toString() => throw StateError('An error message must not be read');
}
