import Testing

/// Parent of every test that runs real taps/aggregates. `.serialized` applies to all nested suites, so live tests
/// never overlap: the IO-thread allocation probe must only see its own aggregate (in parallel, other tests'
/// aggregate setup on IO threads counted ~200 allocations; serial: 0).
@Suite("Live Core Audio", .serialized)
enum LiveCoreAudio {}
