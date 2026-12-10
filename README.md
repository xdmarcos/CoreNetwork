# CoreNetwork
A simple Networking layer offering Async/Await and Combine

## Requirements

Swift 6.2 (Xcode 26 or later). iOS 17, macOS 14, tvOS 17, watchOS 10.

## Concurrency

`ApiClient` is a `final`, `Sendable` class: one instance can be shared across tasks and actors.
Async requests are `@concurrent`, so they run off the caller's actor, and they return their result
as `sending`, so response models don't have to be `Sendable`. `Session`, `EndpointProvider`, the
request and response options, and their encoders and decoders are `Sendable`.

## Errors

Every failure is an `ApiError` with a public `statusCode` (0 when no response arrived), `errorCode`,
`message` and `originalError`. `knownError` tells which `KnownErrors.ErrorCode` it is, if any.

## Logging

Debug builds log each request, response and error with `debugPrint`. Release builds log nothing.

## Migrating from 1.x

- `ApiClient` is `final`: wrap it instead of subclassing it.
- Types that conform to `Session`, `EndpointProvider`, `RequestOptions`, `ResponseOptions`,
  `DataEncoder` or `DataDecoder` must be `Sendable`. For endpoints, compute `body` and `multipart`
  on demand rather than storing them.
- Responses are decoded with `ResponseOptions.decoder`; 1.x always used a new `JSONDecoder`.
