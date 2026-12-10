# CoreNetwork

A small networking layer on top of `URLSession`, with async/await and Combine.

- **Endpoints as values:** each request is an `EndpointProvider`, usually an enum with one case per call.
- **Typed answers:** responses are checked (status code, MIME type) and decoded into your `Decodable` model.
- **One error type:** every failure is an `ApiError` with the HTTP status, a short code and the underlying error.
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
.package(url: "https://github.com/xdmarcos/CoreNetwork.git", from: "2.0.0")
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

    var scheme: CoreHTTPScheme { .https }
    var baseURL: String { "api.example.com" }   // the host only: no scheme, no path

    var path: String {                          // must start with "/"
        switch self {
        case .stop(let id): "/v1/stops/\(id)"
        case .search: "/v1/stops"
        case .addFavorite: "/v1/favorites"
        }
    }

    var method: CoreHTTPMethod {
        switch self {
        case .stop, .search: .get
        case .addFavorite: .post
        }
    }

    var authorization: CoreHTTPAuthorizationMethod? {
        switch self {
        case .addFavorite(_, let token): .bearer(token: token)
        default: nil
        }
    }

    var headers: [CoreHTTPHeaderKey: String]? {
        switch self {
        case .addFavorite: [.contentType: CoreHTTPMimeType.json.rawValue]   // not added for you
        default: nil
        }
    }

    var queryItems: [URLQueryItem]? {
        switch self {
        case .search(let text): [URLQueryItem(name: "q", value: text)]
        default: nil
        }
    }

    var body: [String: Any]? {   // computed on demand: endpoints must be Sendable
        switch self {
        case .addFavorite(let favorite, _): favorite.toDictionary
        default: nil
        }
    }

    var mockFile: String? { nil }
    var multipart: Multipart? { nil }
}
```

`.stop(id: 523)` becomes `GET https://api.example.com/v1/stops/523`.

How the endpoint turns into a `URLRequest`:

| Property | Becomes |
|---|---|
| `scheme`, `baseURL`, `path`, `queryItems` | The URL. A path without a leading `/` can't form a URL and fails with `urlComponents` |
| `method` | The HTTP method |
| `headers` | The request's headers |
| `authorization` | The `Authorization` header, e.g. `Bearer <token>`; also `.basic`, `.digest`, `.aws` |
| `body` | The HTTP body, serialized as JSON; `Encodable.toDictionary` turns a model into this dictionary |
| — | `Accept`, from `RequestOptions.mimeType` (JSON by default) |

`Content-Type` isn't set for a JSON body: add it in `headers`, as above.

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
| `RequestOptions.encoder` | `JSONEncoder()` | Not used by `ApiClient`; pass it to `toDictionary(encoder:)` to build a `body` |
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
| `.encodingBody` | `ERROR-2` | The endpoint's `body` can't be serialized as JSON |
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

## Known limitations

- **Multipart:** `Multipart` has no public initializer or methods, so apps can't build one yet.
  Return `nil` from `multipart`.
- **Interceptors:** `RequestInterceptor`, `RequestAdapter`, `RequestRetrier` and `RetryResult` are
  public, but `ApiClient` doesn't call them. To add headers or retry, wrap `ApiClient` or your `Session`.
- **`mockFile`:** required by `EndpointProvider` but not used. Return `nil`.
- **Empty answers:** every request decodes a model, so a response without a body (for example
  `204 No Content`) fails: with `invalidResponse` under the default options, since it has no MIME type,
  or with `responseContentDataUnavailable` when `mimeTypes` is `nil`.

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
