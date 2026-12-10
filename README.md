# CoreNetwork

A small networking layer on top of `URLSession`, with async/await and Combine.

- **Endpoints as values:** each request is an `EndpointProvider`, usually an enum with one case per call.
- **Typed answers:** responses are checked (status code, MIME type) and decoded into your `Decodable` model.
- **One error type:** every failure is an `ApiError` with the HTTP status, a short code and the underlying error.
- **Interceptors:** adapt every request (for example, add a fresh token) and retry failed ones.
- **Mockable:** view models depend on `ApiClientProtocol`; the client sends through a replaceable `Session`.
- **Swift 6 ready:** strict concurrency; one client can be shared across tasks and actors.

## Requirements

| | Minimum |
|---|---|
| iOS | 17 |
| macOS | 14 |
| tvOS | 17 |
| watchOS | 10 |
| Swift | 6.2 (Xcode 26 or later) |

## Installation

Swift Package Manager:

```swift
.package(url: "https://github.com/xdmarcos/CoreNetwork.git", from: "2.1.0")
```

Then add `CoreNetwork` to your target's dependencies.

## Usage

Create **one** `ApiClient`, for example in your app's composition root, and pass it around as
`any ApiClientProtocol`.

```swift
import CoreNetwork
import SwiftUI

@main
struct MyApp: App {
    private let apiClient = ApiClient()   // uses SessionImpl.shared

    var body: some Scene {
        WindowGroup {
            StopScreen(viewModel: StopViewModel(apiClient: apiClient))
        }
    }
}
```

### Describe the endpoints

```swift
import CoreNetwork
import Foundation

struct NewFavorite: Encodable, Sendable {
    let stopID: Int
    let name: String
}

enum StopsEndpoint: EndpointProvider {
    case stop(id: Int)
    case search(text: String)
    case addFavorite(NewFavorite, token: String)
    case deleteFavorite(id: Int, token: String)

    var scheme: CoreHTTPScheme { .https }
    var baseURL: String { "api.example.com" }   // the host only: no scheme, no path

    var path: String {                          // must start with "/"
        switch self {
        case .stop(let id): "/v1/stops/\(id)"
        case .search: "/v1/stops"
        case .addFavorite: "/v1/favorites"
        case .deleteFavorite(let id, _): "/v1/favorites/\(id)"
        }
    }

    var method: CoreHTTPMethod {
        switch self {
        case .stop, .search: .get
        case .addFavorite: .post
        case .deleteFavorite: .delete
        }
    }

    var authorization: CoreHTTPAuthorizationMethod? {
        switch self {
        case .addFavorite(_, let token), .deleteFavorite(_, let token): .bearer(token: token)
        default: nil
        }
    }

    var queryItems: [URLQueryItem]? {
        switch self {
        case .search(let text): [URLQueryItem(name: "q", value: text)]
        default: nil
        }
    }

    var encodableBody: (any Encodable & Sendable)? {   // sent as JSON
        switch self {
        case .addFavorite(let favorite, _): favorite
        default: nil
        }
    }
}
```

`.stop(id: 523)` becomes `GET https://api.example.com/v1/stops/523`. Only `scheme`, `baseURL`, `path` and
`method` are required; the other properties default to `nil`.

How the endpoint turns into a `URLRequest`:

| Property | Becomes |
|---|---|
| `scheme`, `baseURL`, `path`, `queryItems` | The URL. A path without a leading `/` can't form a URL and fails with `urlComponents` |
| `method` | The HTTP method |
| `headers` | The request's headers |
| `authorization` | The `Authorization` header, e.g. `Bearer <token>`; also `.basic`, `.digest`, `.aws` |
| `multipart` | A `multipart/form-data` body, with its `Content-Type` and `Content-Length` |
| `encodableBody` | A JSON body, encoded with `RequestOptions.encoder` (a `JSONEncoder` by default) |
| `body` | A JSON body from a dictionary, serialized with `JSONSerialization` |
| — | `Accept`, from `RequestOptions.mimeType` (JSON by default) |

The body is the first of `multipart`, `encodableBody` and `body` that isn't `nil`. A JSON body is sent
with `Content-Type: application/json` unless `headers` set another `Content-Type`.

`mockFile` isn't used by CoreNetwork; it's kept so 2.0 endpoints compile, and will be removed in 3.0.

### Uploading files: `Multipart`

```swift
case uploadPhoto(stopID: Int, photo: Data)

var multipart: Multipart? {
    switch self {
    case .uploadPhoto(let stopID, let photo):
        var form = Multipart()
        form.append("\(stopID)", withName: "stopID")
        form.append(fileData: photo, withName: "photo", fileName: "stop.jpg", mimeType: .jpeg)
        return form
    default:
        return nil
    }
}
```

`append(fileURL:withName:)` adds a file from disk, named after it and typed by its extension; it throws if
the file can't be read. `Multipart` is a `Sendable` value, so it's safe to build inside the endpoint.

### MVVM: await the client from a view model

```swift
import CoreNetwork
import Observation
import SwiftUI

struct Stop: Decodable {
    let id: Int
    let name: String
}

@MainActor
@Observable
final class StopViewModel {
    private(set) var stop: Stop?
    private(set) var errorMessage: String?

    private let apiClient: any ApiClientProtocol

    init(apiClient: any ApiClientProtocol) {
        self.apiClient = apiClient
    }

    func load(id: Int) async {
        do {
            stop = try await apiClient.asyncRequest(endpoint: StopsEndpoint.stop(id: id), responseModel: Stop.self)
            errorMessage = nil
        } catch let error as ApiError {
            switch error.knownError {
            case .unauthorized, .forbidden:
                errorMessage = "Please sign in again"
            default:
                errorMessage = error.message
            }
        } catch {
            errorMessage = error.localizedDescription   // not reached: the client only throws ApiError
        }
    }
}

struct StopScreen: View {
    @State var viewModel: StopViewModel

    var body: some View {
        Text(viewModel.stop?.name ?? viewModel.errorMessage ?? "Loading…")
            .task { await viewModel.load(id: 523) }
    }
}
```

The request runs off the main actor (`@concurrent`), so building the request and decoding the answer
never block the UI, and the result comes back to the view model's actor. Response models don't need to
be `Sendable`: the result is returned as `sending`.

**Cancelling:** cancelling the calling task (for example, the view going away under `.task`) cancels the
request. It fails with an `ApiError` whose `knownError` is `.unknown` and whose `originalError` is a
`URLError` with code `.cancelled`.

### Answers without a body: `EmptyResponse`

For a `204 No Content`, or any answer you don't need to read, pass `EmptyResponse.self`:

```swift
_ = try await apiClient.asyncRequest(
    endpoint: StopsEndpoint.deleteFavorite(id: 7, token: token),
    responseModel: EmptyResponse.self
)
```

The status code is still checked. The body and its MIME type are ignored, so an empty answer succeeds.
Any other model still needs a body to decode.

### Combine

```swift
import Combine
import CoreNetwork

var cancellables = Set<AnyCancellable>()

apiClient.combineRequest(endpoint: StopsEndpoint.stop(id: 523), responseModel: Stop.self)
    .receive(on: DispatchQueue.main)   // values arrive on URLSession's queue
    .sink { completion in
        if case .failure(let error) = completion {
            print(error.message)       // error is an ApiError
        }
    } receiveValue: { stop in
        print(stop.name)
    }
    .store(in: &cancellables)
```

The publisher fails with the same `ApiError`s as the async path. An endpoint that can't form a URL
fails at once, without sending anything.

### Request and response options

Each request method has an overload that takes options:

```swift
let decoder = JSONDecoder()
decoder.keyDecodingStrategy = .convertFromSnakeCase
decoder.dateDecodingStrategy = .iso8601

let stop = try await apiClient.asyncRequest(
    endpoint: StopsEndpoint.stop(id: 523),
    responseModel: Stop.self,
    requestOptions: RequestOptionsImpl(mimeType: .json),
    responseOptions: ResponseOptionsImpl(
        decoder: decoder,
        successStatusCodeRange: 200...299,
        mimeTypes: [.json]
    )
)
```

| Option | Default | Effect |
|---|---|---|
| `RequestOptions.mimeType` | `.json` | Sent as the `Accept` header; `nil` sends none |
| `RequestOptions.encoder` | `JSONEncoder()` | Encodes the endpoint's `encodableBody` |
| `ResponseOptions.decoder` | `JSONDecoder()` | Decodes the response body |
| `ResponseOptions.successStatusCodeRange` | `200...299` | A status outside it fails |
| `ResponseOptions.mimeTypes` | `[.json]` | The response's MIME type must be one of them; `nil` accepts any |

Your own types can conform to `RequestOptions`, `ResponseOptions`, `DataEncoder` or `DataDecoder`;
they must be `Sendable`.

### Session

`SessionImpl.shared` wraps a `URLSession` with `SessionImpl.defaultConfiguration`:

| Setting | Value |
|---|---|
| `waitsForConnectivity` | `true`: while offline, a request waits for a connection instead of failing at once |
| `timeoutIntervalForRequest` | 60 s without data |
| `timeoutIntervalForResource` | 300 s for the whole request |

For other settings, give the client its own session:

```swift
let configuration = URLSessionConfiguration.default
configuration.timeoutIntervalForRequest = 20
configuration.waitsForConnectivity = false

let apiClient = ApiClient(session: SessionImpl(configuration: configuration))
```

### Interceptors: adapt and retry

Give the client a `RequestInterceptor` to change every request before it's sent and to decide whether a
failed one is sent again. Both methods have defaults (pass the request through; don't retry), so
implement only what you need:

```swift
import CoreNetwork
import Foundation

/// Your own token storage.
protocol TokenStore: Sendable {
    var current: String { get }
    func refresh(completion: @escaping (Bool) -> Void)
}

final class AuthInterceptor: RequestInterceptor, Sendable {
    private let tokens: any TokenStore

    init(tokens: any TokenStore) {
        self.tokens = tokens
    }

    func adapt(_ urlRequest: URLRequest, using state: RequestAdapterState,
               completion: @escaping (Result<URLRequest, Error>) -> Void) {
        var request = urlRequest
        request.setValue("Bearer \(tokens.current)", forHTTPHeaderField: "Authorization")
        completion(.success(request))
    }

    func retry(_ request: URLRequest, using state: RequestRetryState, dueTo error: Error,
               completion: @escaping (RetryResult) -> Void) {
        guard let apiError = error as? ApiError else { return completion(.doNotRetry) }   // always an ApiError

        switch apiError.knownError {
        case .unauthorized where state.retryCount == 0:
            tokens.refresh { refreshed in completion(refreshed ? .retry : .doNotRetry) }
        case .statusCodeNotAllowed where apiError.statusCode == 503 && state.retryCount < 2:
            completion(.retryWithDelay(2))
        default:
            completion(.doNotRetry)
        }
    }
}

let apiClient = ApiClient(interceptor: AuthInterceptor(tokens: tokens))
```

For every request, async or Combine, the client:

1. builds the `URLRequest` from the endpoint once; if that fails, nothing is sent;
2. calls `adapt` before each attempt. If adapting fails, the request fails with that error;
3. sends it; after any failure (transport, status, MIME type or decoding), calls `retry` with the `ApiError`;
4. on `.retry` sends again (adapting again), on `.retryWithDelay(seconds)` waits first, on `.doNotRetry`
   fails with the attempt's error, and on `.doNotRetryWithError(error)` fails with that error.

The retrier decides when to stop: `RequestRetryState.retryCount` is 0 after the first attempt fails, 1 after
the first retry fails, and so on. `requestID` is the same in every adapt and retry call of one request.
The older `adapt(_:for:completion:)` and `retry(_:for:dueTo:completion:)` still work; the `using:` variants
call them by default. Call each completion handler exactly once, from any thread. Cancelling the calling
task while waiting to retry ends the request with an `ApiError` whose `originalError` is a `CancellationError`.

### Errors

Every failure is an `ApiError`:

| Property | Meaning |
|---|---|
| `statusCode` | The HTTP status, or `0` when the failure happened before a response arrived |
| `errorCode` | A short code such as `ERROR-6` |
| `message` | A readable description |
| `originalError` | The underlying error, e.g. a `URLError` or a `DecodingError` |
| `knownError` | The `KnownErrors.ErrorCode` for CoreNetwork's own codes, `nil` for others |

| `knownError` | Code | When |
|---|---|---|
| `.unknown` | `ERROR-0` | Transport failure (offline, timeout, cancelled…); see `originalError` |
| `.decodingData` | `ERROR-1` | The body doesn't decode into the model; `originalError` is the `DecodingError` |
| `.encodingBody` | `ERROR-2` | The endpoint's `encodableBody` or `body` can't be encoded as JSON; `originalError` has the cause |
| `.invalidResponse` | `ERROR-4` | Not an HTTP response, or it has no MIME type to check |
| `.urlComponents` | `ERROR-5` | The endpoint can't form a URL |
| `.statusCodeNotAllowed` | `ERROR-6` | Status outside the success range (other than 401 and 403) |
| `.mimeTypeNotValid` | `ERROR-7` | MIME type not in `ResponseOptions.mimeTypes` |
| `.responseContentDataUnavailable` | `ERROR-8` | The response body is empty |
| `.unauthorized` | `ERROR-401` | Status 401 |
| `.forbidden` | `ERROR-403` | Status 403 |

`ApiError` is also `Decodable` from a body like `{"errorCode": "…", "message": "…"}`, if your server
sends errors in that shape. The client doesn't decode error bodies itself.

### Logging

Debug builds print each request, response, decoded model and error with `debugPrint`. Release builds
log nothing, because responses can carry personal data.

### Testing your code

Inject a fake `ApiClientProtocol` into view models, or give the real `ApiClient` a fake `Session` to
test your endpoints and models end to end:

```swift
import CoreNetwork
import Foundation

/// Answers every request with the same JSON.
struct FixtureSession: Session {
    let json: String
    var statusCode = 200

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(json.utf8), response)
    }

    func dataTaskPublisher(for request: URLRequest) -> URLSession.DataTaskPublisher {
        URLSession.shared.dataTaskPublisher(for: request)   // can't be faked; see below
    }
}

let client = ApiClient(session: FixtureSession(json: #"{"id": 523, "name": "Abente y Lago"}"#))
let stop = try await client.asyncRequest(endpoint: StopsEndpoint.stop(id: 523), responseModel: Stop.self)
```

`URLSession.DataTaskPublisher` can't be created with your own data. To test Combine code, register a
`URLProtocol` subclass in a `URLSessionConfiguration` and pass it to `SessionImpl(configuration:)`;
the package's own tests do this in `Tests/CoreNetworkTests/StubURLProtocol.swift`.

## What's new in 2.1

Nothing that compiled with 2.0 breaks.

- `ApiClient(session:interceptor:)` calls a `RequestInterceptor` to adapt and retry requests; the new
  `retry(_:using:dueTo:completion:)` receives a `RequestRetryState` with the request's ID and retry count.
- `EndpointProvider.encodableBody` sends a model as JSON, encoded with `RequestOptions.encoder`.
- JSON bodies get `Content-Type: application/json` unless the endpoint sets one.
- `Multipart` can be built by apps, and its body is correct: in 2.0 every read added another closing
  boundary, the `Content-Length` didn't match the body, and the part headers were misspelled.
- `EmptyResponse` for answers without a body.
- Optional endpoint properties default to `nil`; `mockFile` is no longer needed.
- A `body` dictionary that isn't valid JSON (for example, one holding a `Date`) fails with `encodingBody`
  instead of crashing.

## Migrating from 1.x

| 1.x | 2.0 |
|---|---|
| `open class ApiClient`, subclassed to customize | `final class ApiClient`: wrap it, or pass your own `Session` and options |
| Conforming types could hold anything | `Session`, `EndpointProvider`, `RequestOptions`, `ResponseOptions`, `DataEncoder` and `DataDecoder` conformers must be `Sendable`; compute an endpoint's `body` and `multipart` on demand rather than storing them |
| Responses decoded with a new `JSONDecoder` | Decoded with `ResponseOptions.decoder` |
| `ApiError` fields internal | `statusCode`, `errorCode`, `message`, `originalError` and `knownError` are public |
| Requests logged in every build | Logged in debug builds only |

## Development

Open `Package.swift` in Xcode and run the tests (Swift Testing), or run `swift test`. The tests use a
fake `Session` for the async path and a `URLProtocol` stub for `SessionImpl` and Combine, so nothing
goes to the network.

## License

MIT. See [LICENSE](LICENSE).
