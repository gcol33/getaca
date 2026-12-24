# Serves a known file as though it had been downloaded, so processing can be
# exercised end to end without a network.
serves <- function(file) {
  function(url, dest, progress = NULL) {
    file.copy(file$path, dest, overwrite = TRUE)
    list(success = TRUE, reason = NA_character_)
  }
}

unpacker <- function(id = "unpack") {
  processor(id, function(input, output_dir) {
    out <- file.path(output_dir, "unpacked.txt")
    file.copy(input, out)
    out
  })
}

processed_registry <- function(sha, proc = unpacker()) {
  registry("demopkg", list(
    resource("res", "1.0", urls = "https://a.invalid/res.csv",
             sha256 = sha, processor = proc)
  ))
}

test_that("a processed result gets its own slot and its own provenance", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- processed_registry(f$sha256)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  path <- getaca("res", registry = reg, quiet = TRUE)

  expect_true(file.exists(path))
  expect_equal(basename(path), "unpacked.txt")
  expect_match(path, "proc-unpack", fixed = TRUE)
  expect_equal(getaca_info("res", registry = reg)$processor_id, "unpack")
})

test_that("the raw artefact stays reachable beside the processed one", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- processed_registry(f$sha256)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  processed <- getaca("res", registry = reg, quiet = TRUE)
  raw <- getaca("res", registry = reg, processed = FALSE, quiet = TRUE)

  expect_false(identical(raw, processed))
  expect_equal(getaca:::sha256_file(raw), f$sha256)
  expect_true(file.exists(processed))
})

test_that("changing the processor id gives the result a different slot", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  first <- getaca("res", registry = processed_registry(f$sha256, unpacker("unpack")),
                  quiet = TRUE)
  second <- getaca("res", registry = processed_registry(f$sha256, unpacker("unpack-v2")),
                   quiet = TRUE)

  expect_false(identical(first, second))
  expect_true(file.exists(first))
  expect_true(file.exists(second))
})

test_that("a failing processor names itself and the resource it was applied to", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  boom <- processor("boom", function(input, output_dir) stop("could not unpack"))
  reg <- processed_registry(f$sha256, boom)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  expect_error(getaca("res", registry = reg, quiet = TRUE),
               "processor 'boom' failed for demopkg/res@1.0")
  expect_error(getaca("res", registry = reg, quiet = TRUE), "could not unpack")
})

test_that("a failed processor leaves no staging directory behind", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- processed_registry(f$sha256, processor("boom", function(i, o) stop("no")))
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  try(getaca("res", registry = reg, quiet = TRUE), silent = TRUE)

  id <- resource_id("demopkg", "res", "1.0")
  leftovers <- list.files(getaca:::cache_version_dir(id), pattern = "staging")
  expect_length(leftovers, 0L)
})

test_that("a processed resource re-verifies against its raw artefact", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- processed_registry(f$sha256)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  path <- getaca("res", registry = reg, quiet = TRUE)
  expect_equal(getaca("res", registry = reg, verify = TRUE, quiet = TRUE), path)
})

# The returned paths are the processor's own, taken while it was working in the
# staging tree, so a result naming anything outside that tree is not a path the
# rename can carry over and is refused rather than rewritten.
test_that("a processor returning a path outside its output directory is refused", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  elsewhere <- withr::local_tempdir()
  escapes <- processor("escapes", function(input, output_dir) {
    file.path(elsewhere, "not-mine.txt")
  })
  reg <- processed_registry(f$sha256, escapes)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  expect_error(getaca("res", registry = reg, quiet = TRUE),
               "returned a path outside its output directory")
})

test_that("a processed result that cannot be promoted leaves no staging tree", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  id <- resource_id("demopkg", "res", "1.0")
  reg <- processed_registry(f$sha256)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")
  raw <- getaca("res", registry = reg, processed = FALSE, quiet = TRUE)

  expect_error(
    getaca:::apply_processor(id, unpacker(), raw, rename = function(from, to) FALSE),
    "could not promote the processed result"
  )
  leftovers <- list.files(getaca:::cache_version_dir(id), pattern = "staging")
  expect_length(leftovers, 0L)
})

# Reprocessing replaces the slot rather than merging into it, so a stale tree
# from an earlier run cannot leave files the current processor did not write.
test_that("processing again replaces the slot it wrote before", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  id <- resource_id("demopkg", "res", "1.0")
  reg <- processed_registry(f$sha256)
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  first <- getaca("res", registry = reg, quiet = TRUE)
  stale <- file.path(dirname(first), "left-behind.txt")
  getaca:::remove_path(first)
  writeBin(charToRaw("stale"), stale)
  getaca:::drop_entry(id, "unpack")

  second <- getaca("res", registry = reg, quiet = TRUE)

  expect_equal(second, first)
  expect_true(file.exists(second))
  expect_false(file.exists(stale))
})

test_that("prefetch warms every resource a registry declares", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- registry("demopkg", list(
    resource("one", "1.0", urls = "https://a.invalid/one", sha256 = f$sha256),
    resource("two", "1.0", urls = "https://a.invalid/two", sha256 = f$sha256)
  ))
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  paths <- getaca_prefetch(registry = reg, quiet = TRUE)

  expect_length(paths, 2L)
  expect_true(all(file.exists(paths)))
  expect_true(all(getaca_catalogue(registry = reg)$cached))
})

test_that("prefetching a named subset leaves the rest alone", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- registry("demopkg", list(
    resource("one", "1.0", urls = "https://a.invalid/one", sha256 = f$sha256),
    resource("two", "1.0", urls = "https://a.invalid/two", sha256 = f$sha256)
  ))
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")

  getaca_prefetch("one", registry = reg, quiet = TRUE)

  out <- getaca_catalogue(registry = reg)
  expect_equal(out$cached[out$name == "one"], TRUE)
  expect_equal(out$cached[out$name == "two"], FALSE)
})

test_that("prefetching a package that declares nothing says so", {
  expect_error(getaca_prefetch(package = "stats"),
               class = "getaca_error_invalid_registry")
})

# The resources of one call are worked out together, so bytes two of them name
# are moved once however many slots end up holding a view of them.
test_that("prefetch moves a file two resources share once", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- registry("demopkg", list(
    resource("one", "1.0", urls = "https://a.invalid/one", sha256 = f$sha256),
    resource("two", "1.0", urls = "https://a.invalid/two", sha256 = f$sha256)
  ))
  asked <- character()
  testthat::local_mocked_bindings(
    try_one = function(url, dest, progress = NULL) {
      asked <<- c(asked, url)
      file.copy(f$path, dest, overwrite = TRUE)
      list(success = TRUE, reason = NA_character_)
    },
    .package = "getaca"
  )

  paths <- getaca_prefetch(registry = reg, quiet = TRUE)

  expect_equal(asked, "https://a.invalid/one")
  expect_equal(names(paths), c("one", "two"))
  expect_true(all(file.exists(paths)))
})

test_that("prefetch keeps what it could retrieve when one resource cannot be had", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  reg <- registry("demopkg", list(
    resource("gone", "1.0", urls = "https://a.invalid/gone", sha256 = strrep("0", 64)),
    resource("here", "1.0", urls = "https://a.invalid/here", sha256 = f$sha256)
  ))
  testthat::local_mocked_bindings(
    try_one = function(url, dest, progress = NULL) {
      if (grepl("gone$", url)) {
        return(list(success = FALSE, reason = "HTTP 404", http = 404L))
      }
      file.copy(f$path, dest, overwrite = TRUE)
      list(success = TRUE, reason = NA_character_)
    },
    .package = "getaca"
  )

  expect_error(getaca_prefetch(registry = reg, quiet = TRUE),
               class = "getaca_error_unavailable")

  out <- getaca_catalogue(registry = reg)
  expect_equal(out$cached[out$name == "here"], TRUE)
  expect_equal(out$cached[out$name == "gone"], FALSE)
  # Nothing is left held once the call has returned.
  expect_length(list.files(file.path(cache, ".locks")), 0L)
})

test_that("a processor returning several paths is refused, and by name", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")
  two <- processor("unpack", function(input, output_dir) {
    out <- file.path(output_dir, c("a.txt", "b.txt"))
    file.copy(input, out)
    out
  })

  expect_error(
    getaca("res", registry = processed_registry(f$sha256, two), quiet = TRUE),
    "processor 'unpack' must return one path for demopkg/res@1.0, and returned 2"
  )
})

test_that("a processor returning no path is refused the same way", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")
  none <- processor("unpack", function(input, output_dir) invisible(NULL))

  expect_error(
    getaca("res", registry = processed_registry(f$sha256, none), quiet = TRUE),
    "must return one path"
  )
})

test_that("a result that breaks the contract leaves the earlier one in place", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")
  good <- getaca("res", registry = processed_registry(f$sha256), quiet = TRUE)

  id <- resource_id("demopkg", "res", "1.0")
  two <- processor("unpack", function(input, output_dir) {
    file.path(output_dir, c("a.txt", "b.txt"))
  })
  expect_error(getaca:::apply_processor(id, two, f$path), "must return one path")

  expect_true(file.exists(good))
  expect_length(list.files(dirname(dirname(good)), pattern = "staging"), 0)
})

test_that("a prefetch names each path after the resource it belongs to", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  testthat::local_mocked_bindings(try_one = serves(f), .package = "getaca")
  reg <- registry("demopkg", list(
    resource("first", "1.0", urls = "https://a.invalid/first.csv",
             sha256 = f$sha256, processor = unpacker()),
    resource("second", "1.0", urls = "https://a.invalid/second.csv",
             sha256 = f$sha256)
  ))

  paths <- getaca_prefetch(registry = reg, quiet = TRUE)

  expect_named(paths, c("first", "second"))
  expect_match(paths[["first"]], "first/1.0/proc-unpack", fixed = TRUE)
  expect_match(paths[["second"]], "second/1.0/raw", fixed = TRUE)
  expect_identical(getaca_prefetch(character(), registry = reg, quiet = TRUE),
                   stats::setNames(character(), character()))
})
