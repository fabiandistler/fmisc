test_that("with_retry succeeds on first try without retrying", {
  counter <- 0
  f <- function(x) {
    counter <<- counter + 1
    x * 2
  }
  g <- with_retry(f, max_tries = 3, backoff = 0)
  expect_equal(g(21), 42)
  expect_equal(counter, 1)
  expect_true(is_decorated(g))
})

test_that("with_retry retries then succeeds", {
  counter <- 0
  f <- function() {
    counter <<- counter + 1
    if (counter < 3) {
      stop("transient failure")
    }
    "ok"
  }
  g <- with_retry(f, max_tries = 5, backoff = 0, .jitter = FALSE)
  expect_equal(g(), "ok")
  expect_equal(counter, 3)
})

test_that("with_retry exhausts max_tries and raises fmisc_retry_exhausted", {
  counter <- 0
  f <- function() {
    counter <<- counter + 1
    stop("boom")
  }
  g <- with_retry(f, max_tries = 3, backoff = 0)
  expect_error(g(), class = "fmisc_retry_exhausted")
  expect_equal(counter, 3)
})

test_that("with_retry .on_error predicate short-circuits non-matching errors", {
  counter <- 0
  f <- function() {
    counter <<- counter + 1
    stop("boom")
  }
  # Predicate returns FALSE -> re-raise immediately without retry
  g <- with_retry(f, max_tries = 3, backoff = 0, .on_error = function(cnd) {
    FALSE
  })
  expect_error(g(), "boom")
  expect_equal(counter, 1)
})

test_that("with_retry .on_retry callback receives attempt, delay, cnd", {
  counter <- 0
  f <- function() {
    counter <<- counter + 1
    if (counter < 3) {
      stop("transient")
    }
    "done"
  }
  records <- list()
  g <- with_retry(
    f,
    max_tries = 5,
    backoff = 0,
    .jitter = FALSE,
    .on_retry = function(attempt, delay, cnd) {
      records[[length(records) + 1]] <<- list(
        attempt = attempt,
        delay = delay,
        msg = conditionMessage(cnd)
      )
    }
  )
  expect_equal(g(), "done")
  expect_length(records, 2L)
  expect_equal(records[[1]]$attempt, 1L)
  expect_equal(records[[2]]$attempt, 2L)
  expect_equal(records[[1]]$msg, "transient")
})

test_that("with_retry validation errors on bad inputs", {
  expect_error(with_retry("not a function"), class = "fmisc_decorator_error")
  expect_error(
    with_retry(identity, max_tries = 0),
    class = "fmisc_decorator_error"
  )
  expect_error(
    with_retry(identity, backoff = -1),
    class = "fmisc_decorator_error"
  )
  expect_error(
    with_retry(identity, .on_error = 42),
    class = "fmisc_decorator_error"
  )
})

test_that("with_retry .on_error accepts a character vector of classes", {
  counter <- 0
  boom <- function() {
    counter <<- counter + 1
    stop2("server down", class = "http_error_503")
  }
  g <- with_retry(
    boom,
    max_tries = 3,
    backoff = 0,
    .on_error = c("http_error_503", "http_error_502")
  )
  expect_error(g(), class = "fmisc_retry_exhausted")
  expect_equal(counter, 3L)

  counter <- 0
  h <- with_retry(
    boom,
    max_tries = 3,
    backoff = 0,
    .on_error = "http_error_404"
  )
  expect_error(h(), "server down")
  expect_equal(counter, 1L)
})

test_that("with_retry .message toggles retry chatter", {
  collect_messages <- function(expr) {
    msgs <- character(0)
    tryCatch(
      withCallingHandlers(
        expr,
        message = function(m) {
          msgs <<- c(msgs, conditionMessage(m))
          invokeRestart("muffleMessage")
        }
      ),
      error = function(e) NULL
    )
    msgs
  }

  messages <- collect_messages(
    with_retry(
      function() stop2("transient", class = "my_transient"),
      max_tries = 3,
      backoff = 0,
      .jitter = FALSE,
      .message = TRUE
    )()
  )
  expect_length(messages, 2L)
  expect_match(messages[[1]], "attempt 1/3", fixed = TRUE)
  expect_match(messages[[1]], "transient", fixed = TRUE)

  quiet <- collect_messages(
    with_retry(function() stop("boom"), max_tries = 3, backoff = 0)()
  )
  expect_length(quiet, 0L)
})

test_that("with_retry sleeps backoff^attempt seconds before each retry", {
  g <- with_retry(
    function() stop("boom"),
    max_tries = 4,
    backoff = 3,
    .jitter = FALSE
  )
  clock <- install_fake_clock(g)
  expect_error(g(), class = "fmisc_retry_exhausted")
  expect_equal(clock$sleeps, c(3, 9, 27))
})

test_that("with_retry jitter multiplies the delay by a uniform factor", {
  jitter_factor <- withr::with_seed(42, stats::runif(1, 0.5, 1.5))
  g <- with_retry(function() stop("boom"), max_tries = 2, backoff = 2)
  clock <- install_fake_clock(g)
  withr::with_seed(42, expect_error(g(), class = "fmisc_retry_exhausted"))
  expect_equal(clock$sleeps, 2 * jitter_factor)
})

test_that("with_retry accepts max_tries = 1 and needs a class in .on_error", {
  expect_no_error(with_retry(identity, max_tries = 1))
  expect_no_error(with_retry(identity, .on_error = "http_error_503"))
  expect_error(
    with_retry(identity, .on_error = character(0)),
    class = "fmisc_decorator_error"
  )
})

test_that("with_timing attribute mode attaches elapsed and does not print", {
  f <- function(x) x + 1
  g <- with_timing(f, .report = "attribute")
  res <- suppressMessages(g(41))
  expect_equal(as.numeric(res), 42)
  expect_true(!is.null(attr(res, "elapsed")))
  expect_gte(attr(res, "elapsed"), 0)
})

test_that("with_timing callback fires on success and failure", {
  events <- list()
  cb <- function(name, elapsed, ok) {
    events[[length(events) + 1]] <<- list(
      name = name,
      ok = ok,
      elapsed = elapsed
    )
  }
  g <- with_timing(function(x) x, .report = "callback", .callback = cb)
  expect_equal(g(1), 1)
  boom <- with_timing(
    function() stop("no"),
    .report = "callback",
    .callback = cb
  )
  expect_error(boom())
  expect_length(events, 2L)
  expect_true(events[[1]]$ok)
  expect_false(events[[2]]$ok)
})

test_that("with_timing threshold suppresses reporting below cutoff", {
  events <- list()
  cb <- function(name, elapsed, ok) {
    events[[length(events) + 1]] <<- list()
  }
  g <- with_timing(
    function() 1,
    .report = "callback",
    .callback = cb,
    .threshold = Inf
  )
  g()
  expect_length(events, 0L)
})

# proc.time() cannot be faked (see helper-fake-clock.R), so these two tests
# bound the reported time by the time measured around the call.
test_that("with_timing passes the elapsed time to the callback", {
  reported <- NULL
  cb <- function(name, elapsed, ok) {
    reported <<- elapsed
  }
  g <- with_timing(function() "done", .report = "callback", .callback = cb)
  before <- proc.time()[["elapsed"]]
  g()
  after <- proc.time()[["elapsed"]]
  expect_gte(reported, 0)
  expect_lte(reported, after - before)
})

test_that("with_timing attribute mode attaches the elapsed time", {
  g <- with_timing(function() "done", .report = "attribute")
  before <- proc.time()[["elapsed"]]
  elapsed <- attr(g(), "elapsed")
  after <- proc.time()[["elapsed"]]
  expect_gte(elapsed, 0)
  expect_lte(elapsed, after - before)
})

test_that("with_timing accepts .threshold = 0 and rejects a negative one", {
  expect_no_error(with_timing(identity, .threshold = 0))
  expect_error(
    with_timing(identity, .threshold = -1),
    class = "fmisc_decorator_error"
  )
})

test_that("with_logging invokes custom logger with call/success/error events", {
  events <- list()
  logger <- function(event, data) {
    events[[length(events) + 1]] <<- list(event = event, data = data)
  }
  g <- with_logging(function(x, y) x + y, .logger = logger, .log_result = TRUE)
  expect_equal(g(1, 2), 3)
  event_names <- vapply(events, `[[`, character(1), "event")
  expect_true("call" %in% event_names)
  expect_true("success" %in% event_names)

  events2 <- list()
  logger2 <- function(event, data) {
    events2[[length(events2) + 1]] <<- event
  }
  boom <- with_logging(function() stop("oops"), .logger = logger2)
  expect_error(boom(), "oops")
  expect_true("error" %in% events2)
})

test_that("with_logging passes the deparsed arguments and result", {
  logged <- list()
  logger <- function(event, data) logged[[event]] <<- data
  g <- with_logging(function(x, y) x + y, .logger = logger, .log_result = TRUE)
  g(1L, 2L)
  expect_equal(logged$call$args_str, "1L, 2L")
  expect_equal(logged$success$result_str, "3L")
})

test_that("with_cache caches subsequent calls with the same arguments", {
  counter <- 0
  f <- function(x) {
    counter <<- counter + 1
    x * 10
  }
  g <- with_cache(f)
  expect_equal(g(2), 20)
  expect_equal(g(2), 20)
  expect_equal(counter, 1L)
  expect_equal(g(3), 30)
  expect_equal(counter, 2L)
})

test_that("cache_clear forces recompute; cache_info reports size", {
  counter <- 0
  f <- function(x) {
    counter <<- counter + 1
    x
  }
  g <- with_cache(f, .max_size = 100)
  g(1)
  g(2)
  info <- cache_info(g)
  expect_equal(info$backend, "cachem")
  expect_equal(info$size, 2L)
  expect_equal(info$max_n, 100)
  expect_equal(info$max_age, Inf)
  cache_clear(g)
  g(1)
  expect_equal(counter, 3L)
  info2 <- cache_info(g)
  expect_equal(info2$size, 1L)
})

test_that("with_cache .ttl expiry recomputes after window", {
  counter <- 0
  f <- function() {
    counter <<- counter + 1
    counter
  }
  g <- with_cache(f, .ttl = 0.05)
  expect_equal(g(), 1L)
  expect_equal(g(), 1L)
  Sys.sleep(0.1)
  expect_equal(g(), 2L)
})

test_that("with_cache .max_size evicts oldest (LRU)", {
  counter <- 0
  f <- function(x) {
    counter <<- counter + 1
    x
  }
  g <- with_cache(f, .max_size = 2)
  g(1)
  g(2)
  g(3) # evicts key for 1
  expect_equal(cache_info(g)$size, 2L)
  # 1 was evicted, so calling again recomputes
  g(1)
  expect_equal(counter, 4L)
})

test_that("with_cache accepts positive limits and rejects zero", {
  expect_no_error(with_cache(identity, .max_size = 1, .ttl = 1))
  expect_error(
    with_cache(identity, .max_size = 0),
    class = "fmisc_decorator_error"
  )
  expect_error(with_cache(identity, .ttl = 0), class = "fmisc_decorator_error")
})

test_that("with_cache stack label names only the finite limits", {
  expect_equal(attr(with_cache(identity), "fmisc_stack"), "with_cache")
  expect_equal(
    attr(with_cache(identity, .max_size = 10, .ttl = 60), "fmisc_stack"),
    "with_cache(.max_size = 10, .ttl = 60)"
  )
})

test_that("with_rate_limit errors when limit exceeded and .wait=FALSE", {
  g <- with_rate_limit(function() "ok", n = 2, period = 60, .wait = FALSE)
  expect_equal(g(), "ok")
  expect_equal(g(), "ok")
  expect_error(g(), class = "fmisc_rate_limit_exceeded")
})

test_that("with_rate_limit sleeps to obey window when .wait=TRUE", {
  g <- with_rate_limit(function() "ok", n = 1, period = 0.1, .wait = TRUE)
  t0 <- Sys.time()
  g()
  g()
  elapsed <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  expect_gte(elapsed, 0.05) # slack for scheduling jitter
})

test_that("with_rate_limit validates inputs", {
  expect_error(
    with_rate_limit(identity, n = 0),
    class = "fmisc_decorator_error"
  )
  expect_error(
    with_rate_limit(identity, n = 1, period = 0),
    class = "fmisc_decorator_error"
  )
  expect_no_error(with_rate_limit(identity, n = 1, period = 0.5))
})

test_that("with_rate_limit lets the first n calls through without waiting", {
  g <- with_rate_limit(function() "ok", n = 2, period = 10)
  clock <- install_fake_clock(g)
  expect_no_error(g())
  expect_no_error(g())
  expect_length(clock$sleeps, 0L)
})

test_that("with_rate_limit waits until the oldest call leaves the window", {
  g <- with_rate_limit(function() "ok", n = 1, period = 10)
  clock <- install_fake_clock(g)
  g()
  clock$advance(3)
  g()
  expect_equal(clock$sleeps, 7)
})

test_that("with_rate_limit frees a slot when the oldest call is period old", {
  g <- with_rate_limit(function() "ok", n = 1, period = 10, .wait = FALSE)
  clock <- install_fake_clock(g)
  g()
  clock$advance(10)
  expect_no_error(g())
})

test_that("with_rate_limit keeps the calls still in the window after a wait", {
  g <- with_rate_limit(function() "ok", n = 2, period = 10)
  clock <- install_fake_clock(g)
  g() # runs at 1000
  clock$advance(1)
  g() # runs at 1001
  clock$advance(1)
  g() # waits until the call at 1000 expires, runs at 1010
  g() # the call at 1001 is still in the window, waits and runs at 1011
  expect_equal(clock$sleeps, c(8, 1))
})

test_that("decorate composes decorators left-to-right", {
  add1 <- function(x) x + 1
  g <- decorate(
    add1,
    function(fn) with_retry(fn, max_tries = 2, backoff = 0),
    function(fn) with_timing(fn, .report = "attribute")
  )
  res <- g(41)
  expect_equal(as.numeric(res), 42)
  expect_true(is_decorated(g))
})

test_that("is_decorated and undecorate roundtrip through one layer", {
  f <- function(x) x
  g <- with_timing(f, .report = "attribute")
  expect_true(is_decorated(g))
  expect_false(is_decorated(f))
  expect_identical(undecorate(g), f)
  expect_identical(undecorate(f), f)
})

test_that("undecorate(depth =) unwraps multiple layers", {
  f <- function(x) x
  g1 <- with_timing(f, .report = "attribute")
  g2 <- with_logging(g1, .name = "x")
  expect_identical(undecorate(g2), g1)
  expect_identical(undecorate(g2, depth = 2), f)
  expect_identical(undecorate(g2, depth = Inf), f)
  expect_identical(undecorate(g2, depth = 99), f)
  expect_error(undecorate(g2, depth = 0), class = "fmisc_decorator_error")
  expect_error(undecorate(g2, depth = -1), class = "fmisc_decorator_error")
  expect_error(undecorate(g2, depth = "two"), class = "fmisc_decorator_error")
  expect_error(undecorate(g2, depth = NA), class = "fmisc_decorator_error")
  expect_error(undecorate(g2, depth = NaN), class = "fmisc_decorator_error")
})

test_that("undecorate accepts depth = 1 and rejects a depth below 1", {
  expect_no_error(undecorate(identity, depth = 1))
  expect_error(
    undecorate(identity, depth = 0.5),
    class = "fmisc_decorator_error"
  )
})

test_that("pipe composition preserves is_decorated", {
  f <- function(x) x
  g <- f |>
    with_retry(max_tries = 1, backoff = 0) |>
    with_timing(.report = "attribute")
  expect_true(is_decorated(g))
})

test_that("decorator stack accumulates as wrappers compose", {
  f <- function(x) x + 1
  g <- f |>
    with_retry(max_tries = 2, backoff = 0) |>
    with_timing(.report = "attribute")
  expect_equal(
    attr(g, "fmisc_stack"),
    c(
      "with_retry(max_tries = 2L, backoff = 0)",
      'with_timing(.report = "attribute")'
    )
  )
  h <- decorate(
    f,
    function(fn) with_rate_limit(fn, n = 5, period = 1),
    function(fn) with_cache(fn, .ttl = 60)
  )
  expect_length(attr(h, "fmisc_stack"), 2L)
})

test_that("plain functions have no decorator stack", {
  expect_null(attr(function(x) x, "fmisc_stack"))
})

test_that("print.fmisc_decorated shows the stack outermost-first", {
  f <- function(x) x + 1
  g <- f |>
    with_retry(max_tries = 2, backoff = 0) |>
    with_timing(.report = "attribute")
  out <- utils::capture.output(print(g))
  expect_match(out[1], "fmisc_decorated", fixed = TRUE)
  timing_line <- grep("with_timing", out, value = TRUE)
  retry_line <- grep("with_retry", out, value = TRUE)
  expect_length(timing_line, 1L)
  expect_length(retry_line, 1L)
  expect_lt(grep("with_timing", out), grep("with_retry", out))
  expect_output(print(f), "^function")
})

test_that("decorator labels keep a value of exactly 24 characters", {
  name <- strrep("x", 22) # deparses to 24 characters with its quotes
  expect_equal(
    attr(with_logging(identity, .name = name), "fmisc_stack"),
    sprintf('with_logging(.name = "%s")', name)
  )
})

test_that("print.fmisc_decorated keeps a function of exactly 60 characters", {
  inner <- function(x) paste0(x, "0123456789012345678901234567890123")
  fn_str <- paste(deparse(inner), collapse = "")
  expect_equal(nchar(fn_str), 60L)
  out <- utils::capture.output(print(with_timing(inner)))
  expect_equal(out[length(out)], paste0("-> ", fn_str))
})
