test_that("a remote channel may add mirrors and versions", {
  cache <- local_cache()
  bundled <- demo_registry(strrep("a", 64))
  fetched <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0",
             urls = c("https://mirror.invalid/res-1.0.csv",
                      "https://example.invalid/res-1.0.csv"),
             sha256 = strrep("a", 64)),
    resource("res", "2.0",
             urls = "https://example.invalid/res-2.0.csv",
             sha256 = strrep("b", 64))
  ))
  expect_true(getaca:::assert_immutable(bundled, fetched))
})

test_that("a remote channel may not redefine a published version", {
  cache <- local_cache()
  bundled <- demo_registry(strrep("a", 64))
  fetched <- demo_registry(strrep("b", 64))
  expect_error(
    getaca:::assert_immutable(bundled, fetched),
    class = "getaca_error_invalid_registry"
  )
  expect_error(getaca:::assert_immutable(bundled, fetched), "res@1.0")
})

# A version the bundled registry never carried is still fixed once its bytes
# are here: the cache is the other half of what this machine has published.
test_that("a remote channel may not redefine a version only the cache knows", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  seed_cache(registry("demopkg", list(
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = f$sha256)
  )), f)

  bundled <- demo_registry(strrep("a", 64))
  fetched <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("c", 64))
  ))

  expect_error(
    getaca:::assert_immutable(bundled, fetched),
    class = "getaca_error_invalid_registry"
  )
  expect_error(getaca:::assert_immutable(bundled, fetched), "res@2.0")
})

test_that("a warm cache does not stop a remote channel adding a version", {
  cache <- local_cache()
  src <- withr::local_tempdir()
  f <- seed_file(src)
  seed_cache(demo_registry(f$sha256), f)

  bundled <- demo_registry(f$sha256)
  fetched <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = f$sha256),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("c", 64))
  ))

  expect_true(getaca:::assert_immutable(bundled, fetched))
})

test_that("what counts as already published is injectable", {
  bundled <- demo_registry(strrep("a", 64))
  fetched <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("c", 64))
  ))

  expect_true(getaca:::assert_immutable(bundled, fetched, known = character()))
  expect_error(
    getaca:::assert_immutable(bundled, fetched,
                              known = c("res@2.0" = strrep("b", 64))),
    "res@2.0"
  )
})

test_that("resolution collapses to offline under R CMD check", {
  withr::local_envvar(list(
    "_R_CHECK_PACKAGE_NAME_" = "demopkg",
    NOT_CRAN = ""
  ))
  withr::local_options(list(getaca.policy = "current"))
  expect_equal(getaca_policy(), "offline")
})

test_that("NOT_CRAN releases the check clamp", {
  withr::local_envvar(list(
    "_R_CHECK_PACKAGE_NAME_" = "demopkg",
    NOT_CRAN = "true"
  ))
  withr::local_options(list(getaca.policy = "bundled"))
  expect_equal(getaca_policy(), "bundled")
})

test_that("GETACA_OFFLINE forces offline resolution", {
  withr::local_envvar(list(GETACA_OFFLINE = "true", NOT_CRAN = "true"))
  withr::local_options(list(getaca.policy = "current"))
  expect_equal(getaca_policy(), "offline")
})

test_that("an explicit version bypasses channel resolution", {
  reg <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))
  expect_equal(resolve_resource("res", registry = reg)$id$version, "2.0")
  expect_equal(resolve_resource("res", registry = reg, version = "1.0")$id$version, "1.0")
})

test_that("a bare name resolves to the head the registry names, not the last declared", {
  reg <- registry("demopkg", current = c(res = "2026-09"), resources = list(
    resource("res", "2026-09", urls = "https://e.invalid/b", sha256 = strrep("b", 64)),
    resource("res", "2026-03", urls = "https://e.invalid/a", sha256 = strrep("a", 64))
  ))
  expect_equal(resolve_resource("res", registry = reg)$id$version, "2026-09")
})

test_that("a version the channel head does not name still resolves explicitly", {
  reg <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))
  expect_equal(resolve_resource("res", registry = reg, version = "1.0")$id$version, "1.0")
  expect_error(
    resolve_resource("res", registry = reg, version = "3.0"),
    class = "getaca_error_invalid_registry"
  )
})

test_that("a remote channel may move the head without republishing bytes", {
  cache <- local_cache()
  local_registries()
  bundled <- registry("demopkg", current = c(res = "1.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64))
  ), remote = "https://registry.invalid/demopkg.rds", policy = "current")

  moved <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))

  channel <- getaca:::remote_channel(bundled, fetch = function(url, dest) {
    registry_write(moved, dest)
    TRUE
  })

  expect_equal(getaca:::select_record(channel, "res")$version, "2.0")
  expect_equal(getaca:::select_record(bundled, "res")$version, "1.0")
})

test_that("a pin file freezes what an analysis resolves", {
  cache <- local_cache()
  dir <- withr::local_tempdir()
  pins <- file.path(dir, "getaca.pins.rds")
  withr::local_options(list(getaca.pin_file = pins))

  frozen <- registry("demopkg", list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64))
  ))
  saveRDS(list(demopkg = frozen), pins)

  # The installed registry has moved on; the pin holds the analysis in place.
  installed <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))

  expect_equal(resolve_resource("res", registry = installed)$id$version, "2.0")
  expect_equal(
    resolve_resource("res", registry = installed, policy = "pinned")$id$version,
    "1.0"
  )
  expect_equal(
    resolve_resource("res", registry = installed, policy = "pinned")$source,
    "pinned"
  )
})

test_that("a missing pin file says how to make one", {
  cache <- local_cache()
  dir <- withr::local_tempdir()
  withr::local_options(list(getaca.pin_file = file.path(dir, "absent.rds")))
  reg <- demo_registry(strrep("a", 64))

  expect_error(
    resolve_resource("res", registry = reg, policy = "pinned"),
    class = "getaca_error_invalid_registry"
  )
  expect_error(
    resolve_resource("res", registry = reg, policy = "pinned"),
    "getaca_pin"
  )
})

test_that("a pin file that omits the package says which one", {
  cache <- local_cache()
  dir <- withr::local_tempdir()
  pins <- file.path(dir, "getaca.pins.rds")
  withr::local_options(list(getaca.pin_file = pins))
  saveRDS(list(otherpkg = demo_registry(strrep("a", 64), package = "otherpkg")), pins)

  expect_error(
    resolve_resource("res", registry = demo_registry(strrep("a", 64)), policy = "pinned"),
    "records nothing for package 'demopkg'"
  )
})

test_that("a pin file may not redefine a published version either", {
  cache <- local_cache()
  dir <- withr::local_tempdir()
  pins <- file.path(dir, "getaca.pins.rds")
  withr::local_options(list(getaca.pin_file = pins))
  saveRDS(list(demopkg = demo_registry(strrep("b", 64))), pins)

  expect_error(
    resolve_resource("res", registry = demo_registry(strrep("a", 64)), policy = "pinned"),
    class = "getaca_error_invalid_registry"
  )
  # The rule is shared with the remote channel; the message says which of the
  # two is at fault.
  expect_error(
    resolve_resource("res", registry = demo_registry(strrep("a", 64)), policy = "pinned"),
    "the pin file redefines published version"
  )
})

test_that("resolution reports the policy actually in force", {
  reg <- demo_registry(strrep("a", 64))
  withr::local_envvar(list(NOT_CRAN = "true", GETACA_OFFLINE = "", GETACA_POLICY = ""))
  withr::local_options(list(getaca.policy = NULL))

  expect_equal(resolve_resource("res", registry = reg)$policy, "bundled")
  expect_equal(resolve_resource("res", registry = reg, policy = "offline")$policy,
               "offline")
})

test_that("an offline call never reaches the network, whatever the session is set to", {
  cache <- local_cache()
  withr::local_envvar(list(NOT_CRAN = "true", GETACA_OFFLINE = "", GETACA_POLICY = ""))
  withr::local_options(list(getaca.policy = "bundled"))
  testthat::local_mocked_bindings(
    try_one = function(...) stop("the network should not have been reached"),
    .package = "getaca"
  )

  expect_error(
    getaca("res", registry = demo_registry(strrep("a", 64)), policy = "offline"),
    class = "getaca_error_offline"
  )
})

test_that("pinning a package with no registry warns rather than failing", {
  cache <- local_cache()
  dir <- withr::local_tempdir()
  expect_warning(
    getaca_pin("stats", path = file.path(dir, "pins.rds")),
    "ships no getaca registry"
  )
})

test_that("a package with no registry says so, naming the conventional path", {
  expect_error(
    resolve_resource("res", package = "stats"),
    class = "getaca_error_invalid_registry"
  )
  expect_error(resolve_resource("res", package = "stats"), "inst/getaca/registry.rds")
})

test_that("a version that is not declared is reported as one, naming those that are", {
  reg <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))
  expect_error(resolve_resource("res", registry = reg, version = "3.0"),
               "declares no version '3.0' of 'res' \\(has: 1.0, 2.0\\)")
  expect_error(resolve_resource("res", registry = reg, version = "3.0"),
               class = "getaca_error_invalid_registry")
  # A name nobody declared is still reported as a name.
  expect_error(resolve_resource("other", registry = reg),
               "declares no resource named 'other' \\(has: res\\)")
})

test_that("a policy that is not one is refused by name, wherever it was set", {
  withr::local_envvar(list(NOT_CRAN = "true", GETACA_OFFLINE = "",
                           GETACA_POLICY = ""))
  withr::local_options(list(getaca.policy = NULL))
  reg <- registry("demopkg", list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64))
  ))

  expect_error(resolve_resource("res", registry = reg, policy = "curent"),
               "Unknown resolution policy 'curent'")
  withr::local_envvar(list(GETACA_POLICY = "Bundled"))
  expect_error(resolve_resource("res", registry = reg),
               "Unknown resolution policy 'Bundled'")
})

test_that("asking for what is not declared is the caller's mistake, and says so", {
  reg <- registry("demopkg", current = c(res = "2.0"), resources = list(
    resource("res", "1.0", urls = "https://e.invalid/a", sha256 = strrep("a", 64)),
    resource("res", "2.0", urls = "https://e.invalid/b", sha256 = strrep("b", 64))
  ))
  caught <- function(expr) tryCatch(expr, error = function(e) e)

  version <- caught(resolve_resource("res", registry = reg, version = "3.0"))
  expect_s3_class(version, "getaca_error_undeclared")
  expect_equal(version$actor, "user")
  expect_equal(version$has, c("1.0", "2.0"))
  expect_equal(version$version, "3.0")
  expect_no_match(conditionMessage(version), "maintainer")
  expect_no_match(conditionMessage(version), "Invalid getaca registry")

  name <- caught(resolve_resource("other", registry = reg))
  expect_s3_class(name, "getaca_error_undeclared")
  expect_equal(name$actor, "user")
  expect_equal(name$has, "res")
  expect_no_match(conditionMessage(name), "maintainer")

  # The class these were first raised under still catches both.
  expect_s3_class(version, "getaca_error_invalid_registry")
  expect_s3_class(name, "getaca_error_invalid_registry")
})

test_that("an unknown policy is a classed mistake of the caller's", {
  cache <- local_cache()
  withr::local_envvar(list(NOT_CRAN = "true", GETACA_OFFLINE = "",
                           GETACA_POLICY = ""))
  withr::local_options(list(getaca.policy = NULL))
  f <- seed_file(withr::local_tempdir())
  reg <- demo_registry(f$sha256)
  seed_cache(reg, f)

  err <- tryCatch(getaca("res", registry = reg, policy = "curent"),
                  getaca_error = function(e) e)
  expect_s3_class(err, "getaca_error_policy")
  expect_s3_class(err, "getaca_error_invalid_registry")
  expect_equal(err$actor, "user")
  expect_equal(err$policy, "curent")
  expect_no_match(conditionMessage(err), "maintainer")

  # A cached explicit version does not stand in for a policy that means nothing.
  version <- reg$resources[[1]]$version
  expect_error(getaca_info("res", registry = reg, version = version, policy = "curent"),
               class = "getaca_error_policy")
})
