caught <- function(expr) tryCatch(expr, condition = function(e) e)

test_that("an uncached resource is not available, and asking costs no network", {
  cache <- local_cache()
  reg <- demo_registry(strrep("a", 64))

  testthat::local_mocked_bindings(
    try_one = function(...) stop("availability must not reach the network"),
    .package = "getaca"
  )
  expect_false(getaca_available("res", registry = reg))
})

test_that("a cached resource is available", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seed_cache(reg, f)

  expect_true(getaca_available("res", registry = reg))
})

test_that("a cached resource that no longer matches its entry is not available", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)
  corrupt(seeded$path, "truncated")

  expect_false(getaca_available("res", registry = reg))
})

test_that("an unknown resource is not available rather than an error", {
  cache <- local_cache()
  expect_false(getaca_available("nope", registry = demo_registry(strrep("a", 64))))
})

test_that("an unavailable resource degrades to NULL with a message", {
  cache <- local_cache()
  withr::local_envvar(list(GETACA_OFFLINE = "true"))
  reg <- demo_registry(strrep("a", 64))

  expect_message(path <- getaca_optional("res", registry = reg), "abbreviated")
  expect_null(path)
})

test_that("an available resource is returned by the optional accessor", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)

  expect_equal(getaca_optional("res", registry = reg), seeded$path)
})

test_that("an uncached resource skips the test that needs it, naming the remedy", {
  cache <- local_cache()
  reg <- demo_registry(strrep("a", 64))

  cond <- caught(getaca_skip_if_unavailable("res", registry = reg))

  expect_s3_class(cond, "skip")
  expect_match(conditionMessage(cond), "getaca_prefetch")
  expect_match(conditionMessage(cond), "demopkg")
})

test_that("a cached resource skips nothing", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seed_cache(reg, f)

  expect_null(getaca_skip_if_unavailable("res", registry = reg))
})

test_that("a skip names the declaring package when one was given", {
  cache <- local_cache()
  cond <- caught(getaca_skip_if_unavailable("res", package = "stats"))

  expect_s3_class(cond, "skip")
  expect_match(conditionMessage(cond), "stats")
})

test_that("a failing processor degrades to NULL with a message as well", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  testthat::local_mocked_bindings(try_one = serves_file(f), .package = "getaca")
  reg <- demo_registry(f$sha256, processor = processor("bad", function(input, output_dir) {
    stop("boom")
  }))

  expect_message(path <- getaca_optional("res", registry = reg, quiet = TRUE),
                 "processor 'bad' failed")
  expect_null(path)
})

test_that("a lock nobody releases degrades to NULL with a message as well", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  withr::local_options(list(getaca.lock_wait_seconds = 0))
  held <- getaca:::acquire_lock(f$sha256, quiet = TRUE)
  withr::defer(getaca:::release_lock(held))
  testthat::local_mocked_bindings(
    lock_is_stale = function(path) FALSE,
    .package = "getaca"
  )

  expect_message(path <- getaca_optional("res", registry = reg, quiet = TRUE),
                 "timed out waiting")
  expect_null(path)
})

# What a session under the "current" policy holds once the remote registry has
# moved the head: version 2.0 cached, and a bundled registry that never named it.
local_moved_head <- function(file, env = parent.frame()) {
  local_fetchable(env)
  local_registries(env)
  withr::local_envvar(list(GETACA_OFFLINE = "", GETACA_POLICY = ""),
                      .local_envir = env)
  withr::local_options(list(getaca.policy = NULL), .local_envir = env)
  bundled <- registry("demopkg", list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64))
  ), remote = "https://registry.invalid/demopkg.rds", policy = "current")
  moved <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = file$sha256)
  ))
  testthat::local_mocked_bindings(
    try_one = serves_file(file),
    fetch_registry = function(url, dest) {
      registry_write(moved, dest)
      TRUE
    },
    .package = "getaca", .env = env
  )
  bundled
}

test_that("what the remote registry resolved is available and has provenance", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  bundled <- local_moved_head(f)
  path <- getaca("res", registry = bundled, quiet = TRUE)

  expect_true(getaca_available("res", registry = bundled))
  expect_equal(getaca_info("res", registry = bundled)$id$version, "2.0")
  expect_equal(getaca_info("res", registry = bundled)$path, path)
  expect_null(getaca_skip_if_unavailable("res", registry = bundled))
})

test_that("asking about a remote registry never fetches one", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  bundled <- local_moved_head(f)
  testthat::local_mocked_bindings(
    fetch_registry = function(url, dest) stop("availability must not fetch a registry"),
    .package = "getaca"
  )

  expect_false(getaca_available("res", registry = bundled))
  expect_null(getaca_info("res", registry = bundled))
})

test_that("a version only the remote registry named stays reportable without it", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  bundled <- local_moved_head(f)
  path <- getaca("res", registry = bundled, quiet = TRUE)
  getaca_refresh()
  withr::local_options(list(getaca.policy = "bundled"))

  # getaca() would refuse this version under the bundled registry, so it is
  # not available, and it is still here to be described and kept.
  expect_false(getaca_available("res", registry = bundled, version = "2.0"))
  expect_equal(getaca_info("res", registry = bundled, version = "2.0")$path, path)
  expect_true(getaca_keep("res", registry = bundled, version = "2.0")$pinned)
  expect_error(getaca_info("res", registry = bundled, version = "3.0"),
               class = "getaca_error_undeclared")
})

test_that("what a pin file resolves is available, by setting or by argument", {
  cache <- local_cache()
  withr::local_envvar(list(NOT_CRAN = "true", GETACA_OFFLINE = "", GETACA_POLICY = ""))
  f <- seed_file(withr::local_tempdir())
  pins <- file.path(withr::local_tempdir(), "getaca.pins.rds")
  withr::local_options(list(getaca.pin_file = pins, getaca.policy = NULL))
  frozen <- registry("demopkg", list(
    resource("res", "0.9", urls = "https://e.invalid/old", sha256 = f$sha256)
  ))
  saveRDS(list(demopkg = frozen), pins)
  seeded <- seed_cache(frozen, f)
  installed <- demo_registry(strrep("a", 64))

  expect_false(getaca_available("res", registry = installed))
  expect_true(getaca_available("res", registry = installed, policy = "pinned"))
  expect_equal(getaca_info("res", registry = installed, policy = "pinned")$path,
               seeded$path)
  expect_null(getaca_skip_if_unavailable("res", registry = installed,
                                         policy = "pinned"))

  expect_error(getaca_keep("res", registry = installed), "not cached")
  expect_true(getaca_keep("res", registry = installed, policy = "pinned")$pinned)
  expect_true(getaca_info("res", registry = installed, policy = "pinned")$pinned)

  withr::local_options(list(getaca.policy = "pinned"))
  expect_true(getaca_available("res", registry = installed))
  expect_equal(getaca_info("res", registry = installed)$id$version, "0.9")
})
