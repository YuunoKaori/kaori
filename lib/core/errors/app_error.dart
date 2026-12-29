/// Application-level error representation.
sealed class AppError {
  final String message;
  final Object? cause;

  const AppError(this.message, {this.cause});

  @override
  String toString() => 'AppError: $message';
}

/// Network-related errors (timeout, no connection, HTTP errors).
class NetworkError extends AppError {
  final int? statusCode;

  const NetworkError(super.message, {super.cause, this.statusCode});
}

/// Parsing/data errors (malformed data, missing fields).
class DataError extends AppError {
  const DataError(super.message, {super.cause});
}

/// Generic unexpected errors.
class UnexpectedError extends AppError {
  const UnexpectedError(super.message, {super.cause});
}
