test_that("broken entries are swept and their records dropped", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)

  getaca:::remove_path(seeded$path)
  out <- getaca_clean(package = "demopkg", what = "broken")
  expect_equal(nrow(out), 1L)
  expect_equal(out$reason, "broken or incomplete")
  expect_equal(length(getaca:::read_index("demopkg")), 0L)
})

test_that("a dry run reports without removing", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)
  getaca:::remove_path(seeded$path)

  out <- getaca_clean(package = "demopkg", what = "broken", dry_run = TRUE)
  expect_equal(nrow(out), 1L)
  expect_equal(length(getaca:::read_index("demopkg")), 1L)
})

test_that("a healthy cache is left alone", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  reg <- demo_registry(f$sha256)
  seed_cache(reg, f)

  out <- getaca_clean(package = "demopkg", what = c("broken", "superseded"))
  expect_equal(nrow(out), 0L)
  expect_equal(length(getaca:::read_index("demopkg")), 1L)
})

test_that("abandoned transfers are swept once stale", {
  cache <- local_cache()
  tmp <- getaca:::cache_tmp_dir()
  part <- file.path(tmp, "deadbeef.part")
  writeLines("partial", part)
  Sys.setFileTime(part, Sys.time() - 30 * 86400)

  out <- getaca_clean(what = "temp")
  expect_equal(nrow(out), 1L)
  expect_equal(out$reason, "abandoned transfer")
  expect_false(file.exists(part))
})

test_that("a recent transfer is not mistaken for an abandoned one", {
  cache <- local_cache()
  tmp <- getaca:::cache_tmp_dir()
  part <- file.path(tmp, "fresh.part")
  writeLines("partial", part)

  out <- getaca_clean(what = "temp")
  expect_equal(nrow(out), 0L)
  expect_true(file.exists(part))
})

test_that("a pinned entry is never collected", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  reg <- demo_registry(f$sha256)
  seed_cache(reg, f)

  getaca_keep("res", registry = reg)
  expect_true(getaca_info("res", registry = reg)$pinned)

  withr::local_options(list(getaca.max_bytes = 1, getaca.supersede_days = -1))
  out <- getaca_clean(package = "demopkg", what = c("superseded", "lru"))
  expect_equal(nrow(out), 0L)
  expect_equal(length(getaca:::read_index("demopkg")), 1L)
})

test_that("size ceiling eviction takes the least recently used first", {
  cache <- local_cache()
  src <- withr::local_tempdir()

  for (v in c("1.0", "2.0")) {
    f <- seed_file(src, contents = paste0("payload-", v, "\n"), name = paste0(v, ".csv"))
    reg <- demo_registry(f$sha256, version = v)
    seeded <- seed_cache(reg, f)
    e <- seeded$entry
    e$accessed_at <- Sys.time() - if (v == "1.0") 1e6 else 0
    getaca:::put_entry(e)
  }
  expect_equal(length(getaca:::read_index("demopkg")), 2L)

  withr::local_options(list(getaca.max_bytes = 1))
  out <- getaca_clean(package = "demopkg", what = "lru")
  expect_true(nrow(out) >= 1L)
  expect_match(out$resource[1], "@1\\.0$")
})

test_that("an entry under an active lock is never collected", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)

  lock <- getaca:::acquire_lock(seeded$entry$declared_sha256)
  on.exit(getaca:::release_lock(lock))

  withr::local_options(list(getaca.supersede_days = -1, getaca.max_bytes = 1))
  out <- getaca_clean(package = "demopkg", what = c("superseded", "lru"))
  expect_equal(nrow(out), 0L)
})

# What a version is superseded by is whatever the installed registry names now,
# so this sweep is only meaningful against a real declaring package. Retention
# is what separates "superseded" from "collectable": the bytes stay until the
# period passes, which is why an expensive resource is not deleted the moment a
# new version is declared.
test_that("a version the registry no longer names is swept once past retention", {
  cache <- local_cache()
  local_registries()
  src <- withr::local_tempdir()
  old <- seed_file(src, contents = "the old backbone", name = "res-1.0.csv")
  seed_cache(demo_registry(old$sha256, package = "declaringpkg", version = "1.0"), old)
  install_declaring_package(
    "declaringpkg",
    demo_registry(strrep("b", 64), package = "declaringpkg", version = "2.0")
  )

  withr::local_options(list(getaca.supersede_days = 30))
  expect_equal(nrow(getaca_clean(package = "declaringpkg", what = "superseded")), 0L)

  withr::local_options(list(getaca.supersede_days = -1))
  out <- getaca_clean(package = "declaringpkg", what = "superseded")

  expect_equal(nrow(out), 1L)
  expect_equal(out$reason, "superseded version past retention")
  expect_match(out$resource, "@1\\.0$")
  expect_equal(length(getaca:::read_index("declaringpkg")), 0L)
})

test_that("a version the registry still names is kept however old it is", {
  cache <- local_cache()
  local_registries()
  src <- withr::local_tempdir()
  f <- seed_file(src, contents = "still declared")
  reg <- demo_registry(f$sha256, package = "declaringpkg")
  seed_cache(reg, f)
  install_declaring_package("declaringpkg", reg)

  withr::local_options(list(getaca.supersede_days = -1))
  out <- getaca_clean(package = "declaringpkg", what = "superseded")

  expect_equal(nrow(out), 0L)
  expect_equal(length(getaca:::read_index("declaringpkg")), 1L)
})

# Eviction is a means to get back under the ceiling, not an end, so it stops at
# the first entry that achieves it rather than emptying the cache.
test_that("eviction stops once the cache is back under the ceiling", {
  cache <- local_cache()
  src <- withr::local_tempdir()

  for (v in c("1.0", "2.0", "3.0")) {
    f <- seed_file(src, contents = strrep(v, 100), name = paste0(v, ".csv"))
    seeded <- seed_cache(demo_registry(f$sha256, version = v), f)
    e <- seeded$entry
    e$accessed_at <- Sys.time() - switch(v, "1.0" = 1e6, "2.0" = 1e5, 0)
    getaca:::put_entry(e)
  }

  # Three 300 byte resources against a 700 byte ceiling: dropping the oldest
  # clears it, so the other two stay.
  withr::local_options(list(getaca.max_bytes = 700))
  out <- getaca_clean(package = "demopkg", what = "lru")

  expect_equal(nrow(out), 1L)
  expect_match(out$resource, "@1\\.0$")
  expect_equal(length(getaca:::read_index("demopkg")), 2L)
})

test_that("keeping a resource that was never cached says so", {
  cache <- local_cache()
  reg <- demo_registry(strrep("a", 64))

  expect_error(getaca_keep("res", registry = reg), "is not cached")
})

test_that("a blob that is already gone contributes nothing to free", {
  cache <- local_cache()
  expect_equal(getaca:::blob_bytes(strrep("a", 64)), 0)
})

# A deliberate removal: the copy is healthy, current and declared, so none of
# the sweeps that run on their own would touch it.
test_that("a cached copy is removed on request, and its bytes with it", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)

  expect_equal(nrow(getaca_clean("res", package = "demopkg")), 0L)

  out <- getaca_clean("res", package = "demopkg", what = "cached")
  expect_equal(out$reason[1], "removed on request")
  expect_equal(length(getaca:::read_index("demopkg")), 0L)
  expect_false(file.exists(seeded$path))
  expect_false(getaca:::blob_exists(f$sha256))
})

test_that("removal on request is never part of an unqualified clean", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  seeded <- seed_cache(demo_registry(f$sha256), f)

  getaca_clean()
  expect_true(file.exists(seeded$path))
})

test_that("removal on request can be held to one version", {
  cache <- local_cache()
  old <- seed_file(withr::local_tempdir(), contents = "older")
  new <- seed_file(withr::local_tempdir(), contents = "newer")
  reg <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://example.invalid/res-1.0.csv", sha256 = old$sha256),
    resource("res", "2.0", urls = "https://example.invalid/res-2.0.csv", sha256 = new$sha256)
  ))
  rec <- reg$resources
  for (i in seq_along(rec)) {
    id <- resource_id("demopkg", "res", rec[[i]]$version)
    f <- list(old, new)[[i]]
    staged <- file.path(getaca:::cache_tmp_dir(), paste0("v", i))
    file.copy(f$path, staged)
    getaca:::admit(staged, f$sha256)
    placed <- getaca:::place(id, rec[[i]])
    getaca:::put_entry(getaca:::new_entry(id, rec[[i]], placed$path, f$sha256,
                                          source = "bundled",
                                          digest = registry_digest(reg),
                                          url_used = rec[[i]]$urls[1],
                                          link = placed$link))
  }

  out <- getaca_clean("res", package = "demopkg", version = "1.0",
                      what = "cached", dry_run = TRUE)
  expect_equal(out$resource, "demopkg/res@1.0")
  expect_equal(length(getaca:::read_index("demopkg")), 2L)

  getaca_clean("res", package = "demopkg", version = "1.0", what = "cached")
  left <- getaca:::read_index("demopkg")
  expect_equal(vapply(left, function(e) e$id$version, character(1), USE.NAMES = FALSE), "2.0")
  expect_true(getaca:::blob_exists(new$sha256))
  expect_false(getaca:::blob_exists(old$sha256))
})

test_that("removal on request takes a pinned copy and leaves a locked one", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seeded <- seed_cache(reg, f)
  getaca_keep("res", registry = reg)

  lock <- getaca:::acquire_lock(f$sha256)
  expect_equal(nrow(getaca_clean("res", package = "demopkg", what = "cached")), 0L)
  expect_true(file.exists(seeded$path))
  getaca:::release_lock(lock)

  getaca_clean("res", package = "demopkg", what = "cached")
  expect_false(file.exists(seeded$path))
})

# A lock directory left by a session that has gone protects nothing, and a blob
# under one is as unreferenced as any other.
test_that("a lock nobody is behind any more does not keep bytes alive", {
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir())
  staged <- file.path(getaca:::cache_tmp_dir(), "orphan")
  file.copy(f$path, staged)
  getaca:::admit(staged, f$sha256)
  path <- getaca:::lock_dir(f$sha256)
  dir.create(path)
  getaca:::write_holder(path, list(pid = 4242L, host = "another-machine", start = 100))
  Sys.setFileTime(getaca:::holder_path(path), Sys.time() - 86400)

  getaca_clean(what = "unreferenced")
  expect_false(getaca:::blob_exists(f$sha256))
})

# A processed entry names what its processor returned. The raw view it was made
# from, and whatever else the processor wrote, are named by no entry, and where
# the view is a link it holds the bytes after the store has let them go.
test_that("removing a processed copy leaves nothing of it in the slot", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  proc <- processor("split", function(input, output_dir) {
    file.copy(input, file.path(output_dir, "other.txt"))
    out <- file.path(output_dir, "main.txt")
    file.copy(input, out)
    out
  })
  reg <- demo_registry(f$sha256, processor = proc)
  testthat::local_mocked_bindings(try_one = serves_file(f), .package = "getaca")
  getaca("res", registry = reg, quiet = TRUE)
  slot <- file.path(cache, "demopkg", "res", "1.0")
  expect_true(file.exists(file.path(slot, "raw", "res-1.0.csv")))

  getaca_clean("res", package = "demopkg", what = "cached")

  expect_equal(length(getaca:::read_index("demopkg")), 0L)
  expect_false(getaca:::blob_exists(f$sha256))
  expect_equal(list.files(slot, recursive = TRUE), character())
})

test_that("removing a processed copy keeps the raw one that is still named", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  proc <- processor("copy", function(input, output_dir) {
    out <- file.path(output_dir, "main.txt")
    file.copy(input, out)
    out
  })
  reg <- demo_registry(f$sha256, processor = proc)
  testthat::local_mocked_bindings(try_one = serves_file(f), .package = "getaca")
  getaca("res", registry = reg, quiet = TRUE)
  raw <- getaca("res", registry = reg, processed = FALSE, quiet = TRUE)

  getaca:::drop_cached(getaca_info("res", registry = reg))

  expect_null(getaca_info("res", registry = reg))
  expect_true(file.exists(raw))
  expect_equal(getaca:::sha256_file(raw), f$sha256)
  expect_true(getaca_available("res", registry = reg, processed = FALSE))
})

# Under "current" the remote registry runs ahead of the installed one. Here the
# installed registry names 1.0 and the remote, published a day later, 2.0.
local_remote_version <- function(installed_at = Sys.time() - 2 * 86400,
                                 env = parent.frame()) {
  local_cache(env)
  local_registries(env)
  src <- withr::local_tempdir(.local_envir = env)
  f <- seed_file(src, contents = "published remotely")
  remote <- demo_registry(f$sha256, package = "declaringpkg", version = "2.0")
  remote$created <- Sys.time() - 86400
  seeded <- seed_cache(remote, f)
  entry <- seeded$entry
  entry$source <- "current"
  entry$registry_created <- remote$created
  getaca:::put_entry(entry)

  bundled <- registry("declaringpkg", list(
    resource("res", "1.0", urls = "https://example.invalid/res-1.0.csv",
             sha256 = strrep("b", 64))
  ), remote = "https://registry.invalid/declaringpkg.rds")
  lib <- install_declaring_package("declaringpkg", bundled, env = env)
  registry_write(bundled, file.path(lib, "declaringpkg", "getaca", "registry.rds"),
                 created = installed_at)
  withr::local_options(list(getaca.supersede_days = -1), .local_envir = env)
  list(remote = remote, entry = entry)
}

test_that("a remotely published version is not superseded by an older bundled registry", {
  local_remote_version()

  expect_equal(nrow(getaca_clean(package = "declaringpkg", what = "superseded")), 0L)
  expect_equal(length(getaca:::read_index("declaringpkg")), 1L)
})

test_that("an installed registry written later does supersede it", {
  local_remote_version(installed_at = Sys.time())

  out <- getaca_clean(package = "declaringpkg", what = "superseded")
  expect_equal(out$resource, "declaringpkg/res@2.0")
})

test_that("a version the remote registry of this session names is kept", {
  made <- local_remote_version(installed_at = Sys.time())
  key <- getaca:::remote_key(registry_for("declaringpkg"))
  assign(key, made$remote, envir = getaca:::remote_cache)

  expect_equal(nrow(getaca_clean(package = "declaringpkg", what = "superseded")), 0L)
})

test_that("a version the pin file names is kept", {
  made <- local_remote_version(installed_at = Sys.time())
  pins <- withr::local_tempfile(fileext = ".rds")
  saveRDS(list(declaringpkg = made$remote), pins)
  withr::local_options(list(getaca.pin_file = pins))

  expect_equal(nrow(getaca_clean(package = "declaringpkg", what = "superseded")), 0L)
})

# A processed copy that broke is still wanted, and the raw one beside it is what
# rebuilds it without a transfer.
local_broken_processed <- function(env = parent.frame()) {
  local_fetchable(env)
  cache <- local_cache(env)
  f <- seed_file(withr::local_tempdir(.local_envir = env), contents = "payload")
  proc <- processor("copy", function(input, output_dir) {
    out <- file.path(output_dir, "main.txt")
    file.copy(input, out)
    out
  })
  reg <- demo_registry(f$sha256, processor = proc)
  testthat::with_mocked_bindings(
    path <- getaca("res", registry = reg, quiet = TRUE),
    try_one = serves_file(f), .package = "getaca"
  )
  getaca:::remove_path(path)
  list(file = f, registry = reg, path = path,
       slot = file.path(cache, "demopkg", "res", "1.0"))
}

no_transfer <- function(...) stop("nothing should have been transferred")

test_that("sweeping a broken processed copy leaves the raw one to rebuild from", {
  made <- local_broken_processed()
  getaca:::gc_opportunistic("demopkg")
  # The grace period runs from the sweep, so a second one changes nothing.
  getaca:::gc_opportunistic("demopkg")
  expect_equal(length(getaca:::read_index("demopkg")), 0L)

  testthat::local_mocked_bindings(try_one = no_transfer, .package = "getaca")
  path <- getaca("res", registry = made$registry, quiet = TRUE)
  expect_equal(getaca:::sha256_file(path), made$file$sha256)
})

test_that("a raw copy nothing names is collected once it is old", {
  made <- local_broken_processed()
  getaca_clean(package = "demopkg", what = "broken")
  fresh <- getaca_clean(package = "demopkg", what = "unreferenced", dry_run = TRUE)
  expect_false("no cache entry names this copy" %in% fresh$reason)

  withr::local_options(list(getaca.temp_days = -1))
  out <- getaca_clean(package = "demopkg", what = "unreferenced", dry_run = TRUE)
  expect_true("no cache entry names this copy" %in% out$reason)
  expect_true(dir.exists(made$slot))

  lock <- getaca:::acquire_lock(made$file$sha256)
  getaca_clean(package = "demopkg", what = "unreferenced")
  expect_true(dir.exists(made$slot))
  getaca:::release_lock(lock)

  getaca_clean(package = "demopkg", what = "unreferenced")
  expect_false(dir.exists(made$slot))
  expect_false(getaca:::blob_exists(made$file$sha256))
})

test_that("a raw copy nothing names goes at once on request", {
  made <- local_broken_processed()
  getaca_clean(package = "demopkg", what = "broken")

  other <- getaca_clean("other", package = "demopkg", what = "cached", dry_run = TRUE)
  expect_false("demopkg/res@1.0" %in% other$resource)
  out <- getaca_clean("res", package = "demopkg", what = "cached")
  expect_equal(out$resource[1], "demopkg/res@1.0")
  expect_false(dir.exists(made$slot))
})

test_that("an index that cannot be read condemns no slot", {
  local_cache()
  f <- seed_file(withr::local_tempdir())
  seeded <- seed_cache(demo_registry(f$sha256), f)
  writeLines("damaged", getaca:::index_path("demopkg"))

  withr::local_options(list(getaca.temp_days = -1))
  getaca_clean(package = "demopkg", what = "unreferenced")
  expect_true(file.exists(seeded$path))
})

test_that("a broken entry under a lock is left for a later sweep, with its slot", {
  made <- local_broken_processed()
  lock <- getaca:::acquire_lock(made$file$sha256)
  expect_equal(nrow(getaca_clean(package = "demopkg", what = "broken")), 0L)
  expect_equal(length(getaca:::read_index("demopkg")), 1L)
  getaca:::release_lock(lock)

  expect_equal(nrow(getaca_clean(package = "demopkg", what = "broken")), 1L)
})

test_that("removing a processed copy takes everything its processor wrote", {
  local_fetchable()
  cache <- local_cache()
  f <- seed_file(withr::local_tempdir(), contents = "payload")
  proc <- processor("split", function(input, output_dir) {
    file.copy(input, file.path(output_dir, "other.txt"))
    out <- file.path(output_dir, "main.txt")
    file.copy(input, out)
    out
  })
  reg <- demo_registry(f$sha256, processor = proc)
  testthat::local_mocked_bindings(try_one = serves_file(f), .package = "getaca")
  getaca("res", registry = reg, quiet = TRUE)
  raw <- getaca("res", registry = reg, processed = FALSE, quiet = TRUE)

  getaca:::drop_cached(getaca_info("res", registry = reg))

  expect_true(file.exists(raw))
  expect_false(dir.exists(file.path(cache, "demopkg", "res", "1.0", "proc-split")))
})
