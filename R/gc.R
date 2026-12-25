#' Active cache management
#'
#' CRAN policy permits a package to use `tools::R_user_dir()` "provided that by
#' default sizes are kept as small as possible and the contents are actively
#' managed (including removing outdated material)". Actively managed means the
#' package has a retention policy, not that it ships a function users might
#' discover. getaca therefore collects conservatively after every successful
#' retrieval, and [getaca_clean()] exists for the deliberate case.
#'
#' Removal order, cheapest and safest first:
#' \enumerate{
#'   \item broken and incomplete material
#'   \item abandoned temporary transfers
#'   \item superseded unpinned versions, once past the retention period. A
#'     version is superseded when neither the bundled registry, the remote
#'     registry this session has read nor the pin file names it, and one of
#'     them is at least as recent as the registry state it was resolved from
#'   \item least recently used unpinned resources, only when over the size
#'     ceiling
#'   \item bytes in the store that no declaration references any more, and
#'     raw copies in a version slot that no cache entry names, once those are
#'     as old as an abandoned transfer. Such a copy stays behind when a
#'     processed result broke or its processor failed, and saves the transfer
#'     if the resource is asked for again.
#' }
#'
#' "Superseded" and "not recently used" are different states and age on
#' different clocks, so an expensive resource is not deleted merely for being
#' old.
#'
#' A version slot holds a name for bytes the store owns, so the sweeps above
#' remove names. Bytes go once the last name for them does, which is why the
#' store sweep runs last.
#'
#' Never removed by those: pinned entries and anything under an active lock. A
#' version one of those registries still names is not superseded, and goes only
#' when the cache is over its ceiling.
#'
#' One further sweep is never run unless asked for. `"cached"` removes every
#' cached copy the `name`, `package` and `version` arguments select, whatever
#' state it is in and whether or not it is pinned, and then the bytes nothing
#' references any more. It is how a resource you are finished with is given
#' its disk back, and how a copy is dropped so that the next [getaca()] call
#' fetches it again. Only a copy under an active lock is left.
#'
#' @name getaca-gc
NULL

#' @rdname getaca-gc
#' @param name Restrict to one resource name.
#' @param package Restrict to one declaring package. `NULL` means all.
#' @param what Which sweeps to run. Any of `"broken"`, `"temp"`,
#'   `"superseded"`, `"lru"`, `"unreferenced"`, which together are the
#'   default, and `"cached"`, which runs only when named.
#' @param dry_run Report what would be removed without removing it.
#' @param version Restrict to one version of the resources selected.
#' @return A data frame of affected entries, invisibly when acting.
#' @export
#'
#' @examples
#' getaca_clean(dry_run = TRUE)
#'
#' # Everything cached for one resource, as a report of what would go:
#' getaca_clean("backbone", package = "yourpkg", what = "cached", dry_run = TRUE)
getaca_clean <- function(name = NULL, package = NULL,
                         what = c("broken", "temp", "superseded", "lru",
                                  "unreferenced"),
                         dry_run = FALSE, version = NULL) {
  what <- match.arg(what, c(SWEEPS, "cached"), several.ok = TRUE)
  # Removing a name frees nothing while the store still holds the bytes, and
  # freeing them is what a deliberate removal is for.
  if ("cached" %in% what) what <- union(what, "unreferenced")
  pkgs <- package %||% list_cached_packages()
  removed <- list()

  if ("temp" %in% what) {
    removed <- c(removed, list(sweep_temp(dry_run)))
  }
  for (p in pkgs) {
    if (any(c("cached", "unreferenced") %in% what)) {
      removed <- c(removed, list(sweep_slots(p, name, version, dry_run,
                                             on_request = "cached" %in% what)))
    }
    index <- entries_for(p, name, version)
    if (!length(index)) next
    if ("cached" %in% what) {
      removed <- c(removed, list(sweep_cached(index, dry_run)))
      if (!dry_run) index <- entries_for(p, name, version)
    }
    if ("broken" %in% what)     removed <- c(removed, list(sweep_broken(index, dry_run)))
    if ("superseded" %in% what) removed <- c(removed, list(sweep_superseded(p, index, dry_run)))
  }
  # The ceiling is a property of the cache rather than of one package, and
  # under a shared store evicting a name frees nothing until the last name for
  # those bytes is gone. Both need every package in view at once.
  if ("lru" %in% what) {
    removed <- c(removed, list(sweep_lru(unlist(lapply(pkgs, entries_for, name = name,
                                                       version = version),
                                                recursive = FALSE, use.names = FALSE),
                                         dry_run)))
  }
  if ("unreferenced" %in% what) {
    removed <- c(removed, list(sweep_unreferenced(dry_run)))
  }

  out <- do.call(rbind, Filter(function(x) !is.null(x) && nrow(x), removed))
  if (is.null(out)) out <- empty_removal()
  if (dry_run) return(out)
  invisible(out)
}

# The sweeps that only ever remove what is no longer wanted, and so run
# without being asked for.
SWEEPS <- c("broken", "temp", "superseded", "lru", "unreferenced")

entries_for <- function(package, name = NULL, version = NULL) {
  Filter(function(e) {
    (is.null(name) || identical(e$id$name, name)) &&
      (is.null(version) || identical(e$id$version, version))
  }, read_index(package))
}

# A deliberate removal. What a pin holds off is collection, and this is the
# caller saying which copies are to go; what it cannot override is another
# session at work on the same bytes.
sweep_cached <- function(index, dry_run) {
  chosen <- Filter(function(e) !locked(e), index)
  if (!length(chosen)) return(NULL)
  out <- do.call(rbind, lapply(chosen, function(e) {
    removal_row(e$package, format(e$id), "removed on request", e$path)
  }))
  if (!dry_run) for (e in chosen) drop_cached(e)
  out
}

empty_removal <- function() {
  data.frame(package = character(), resource = character(), reason = character(),
             bytes = numeric(), path = character(), stringsAsFactors = FALSE)
}

removal_row <- function(package, resource, reason, path) {
  data.frame(package = package, resource = resource, reason = reason,
             bytes = tryCatch(file_size(path), error = function(e) NA_real_),
             path = path, stringsAsFactors = FALSE)
}

# Removing a cached copy: the slot's name for the bytes, then the record that
# named it. The bytes themselves stay until nothing references them.
drop_cached <- function(entry, keep_raw = FALSE) {
  remove_view(entry)
  drop_entry(entry$id, entry$processor_id)
  drop_unnamed_slot(entry, keep_raw)
}

# What a version slot holds beyond the paths its entries name. The raw view a
# processor read from is named by no entry at all unless the raw artefact was
# asked for as well. Once the last entry for a version is gone nothing reaches
# it, and where the view is a link it would go on holding the bytes after the
# store had let them go.
#
# With `keep_raw` a raw view stays, because the resource is still wanted and
# adopt() can rebuild it from there without a transfer. The slot is dated now,
# which is what sweep_slots() counts its retention from.
#
# A slot under a lock is left alone: a retrieval places the raw view before it
# writes the entry that names it.
drop_unnamed_slot <- function(entry, keep_raw = FALSE) {
  id <- entry$id
  named <- vapply(read_index(id$package), function(e) version_key(e$id),
                  character(1))
  if (version_key(id) %in% named || locked(entry)) return(invisible(NULL))
  slot <- cache_version_dir(id)
  if (!dir.exists(slot)) return(invisible(NULL))
  if (keep_raw && !is.null(raw_file_for(id))) {
    Sys.setFileTime(slot, Sys.time())
    return(invisible(NULL))
  }
  remove_path(slot)
  reseal_blob(entry_blob(entry))
  invisible(NULL)
}

# Slots no entry names: the raw view kept when a processed copy broke, or left
# by a processor that failed. Each saves a transfer if the resource is asked
# for again, so it is kept as long as an abandoned transfer is, and goes at
# once when its removal is requested.
sweep_slots <- function(package, name, version, dry_run, on_request = FALSE) {
  slots <- unnamed_slots(package, name, version)
  if (!on_request) {
    slots <- Filter(function(id) slot_age_days(id) > setting_temp_days(), slots)
  }
  slots <- Filter(function(id) !any(vapply(slot_digests(id), lock_is_live, logical(1))),
                  slots)
  if (!length(slots)) return(NULL)
  reason <- if (on_request) "removed on request" else "no cache entry names this copy"
  out <- do.call(rbind, lapply(slots, function(id) {
    removal_row(package, format(id), reason, cache_version_dir(id))
  }))
  if (!dry_run) for (id in slots) {
    shas <- slot_digests(id)
    remove_path(cache_version_dir(id))
    for (sha in shas) reseal_blob(sha)
  }
  out
}

# An index that is absent or unreadable names nothing, which is not the same as
# nothing being named, so then no slot is reported.
unnamed_slots <- function(package, name = NULL, version = NULL) {
  index <- tryCatch(suppressWarnings(readRDS(index_path(package))),
                    error = function(e) NULL)
  if (!is.list(index)) return(list())
  named <- vapply(index, function(e) version_key(e$id), character(1))
  subdirs <- function(path) list.dirs(path, full.names = FALSE, recursive = FALSE)
  names <- subdirs(cache_pkg_dir(package))
  if (!is.null(name)) names <- intersect(names, name)
  ids <- unlist(lapply(names, function(n) {
    versions <- subdirs(file.path(cache_pkg_dir(package), n))
    if (!is.null(version)) versions <- intersect(versions, version)
    lapply(versions, function(v) resource_id(package, n, v))
  }), recursive = FALSE)
  Filter(function(id) {
    !version_key(id) %in% named && length(slot_files(cache_raw_dir(id))) > 0L
  }, ids)
}

slot_files <- function(dir) {
  files <- list.files(dir, full.names = TRUE)
  files[file.exists(files)]
}

# Read off the raw bytes, since a slot no entry names has nothing recording
# which digest it was locked under.
slot_digests <- function(id) {
  vapply(slot_files(cache_raw_dir(id)), sha256_file, character(1), USE.NAMES = FALSE)
}

# A linked view carries the date of its blob, so the directories say when the
# slot was last worked on.
slot_age_days <- function(id) {
  dirs <- list.dirs(cache_version_dir(id))
  as.numeric(difftime(Sys.time(), max(file.info(dirs)$mtime), units = "days"))
}

sweep_temp <- function(dry_run) {
  d <- file.path(getaca_cache_dir(), ".tmp")
  if (!dir.exists(d)) return(NULL)
  files <- list.files(d, full.names = TRUE)
  if (!length(files)) return(NULL)
  age <- as.numeric(difftime(Sys.time(), file.info(files)$mtime, units = "days"))
  stale <- files[!is.na(age) & age > setting_temp_days()]
  if (!length(stale)) return(NULL)
  out <- do.call(rbind, lapply(stale, function(f) {
    removal_row(NA_character_, NA_character_, "abandoned transfer", f)
  }))
  if (!dry_run) for (f in stale) remove_path(f)
  out
}

sweep_broken <- function(index, dry_run) {
  bad <- Filter(function(e) {
    (!path_exists(e$path) || !cheap_check_ok(e)) && !locked(e)
  }, index)
  if (!length(bad)) return(NULL)
  out <- do.call(rbind, lapply(bad, function(e) {
    removal_row(e$package, format(e$id), "broken or incomplete", e$path)
  }))
  if (!dry_run) for (e in bad) drop_cached(e, keep_raw = TRUE)
  out
}

sweep_superseded <- function(package, index, dry_run) {
  superseded <- superseded_test(package)
  cutoff <- Sys.time() - setting_supersede_days() * 86400

  candidates <- Filter(function(e) {
    !isTRUE(e$pinned) && e$accessed_at < cutoff && superseded(e) && !locked(e)
  }, index)
  if (!length(candidates)) return(NULL)

  out <- do.call(rbind, lapply(candidates, function(e) {
    removal_row(e$package, format(e$id), "superseded version past retention", e$path)
  }))
  if (!dry_run) for (e in candidates) drop_cached(e)
  out
}

# Whether an entry's version has been left behind, judged against every
# declaration state this machine can read without a transfer: the bundled
# registry, the remote one where the session holds it, and the pin file.
#
# A version none of them names was superseded only if one of them is at least as
# recent as the state that resolved it. Under the "current" policy the remote
# registry runs ahead of the installed one, and an older state not naming a
# newer version says nothing about it. An entry or a state carrying no date
# leaves nothing to order, and then being unnamed decides. So it does for a
# package that is no longer installed, since nothing will ask for its versions.
superseded_test <- function(package) {
  reg <- tryCatch(registry_for(package), error = function(e) NULL)
  pinned <- tryCatch(read_pins()[[package]], error = function(e) NULL)
  states <- Filter(Negate(is.null), list(reg, if (!is.null(reg)) remote_known(reg), pinned))
  named <- unlist(lapply(states, function(s) {
    vapply(s$resources, version_key, character(1))
  }), use.names = FALSE)
  dates <- unlist(lapply(states, function(s) as.numeric(s$created %||% NA)))
  newest <- if (is.null(reg) || !any(!is.na(dates))) NA else max(dates, na.rm = TRUE)

  function(entry) {
    if (version_key(entry$id) %in% named) return(FALSE)
    !isTRUE(as.numeric(entry$registry_created %||% NA) > newest)
  }
}

sweep_lru <- function(candidates, dry_run) {
  total <- cache_bytes()
  ceiling_bytes <- setting_max_bytes()
  if (total <= ceiling_bytes) return(NULL)

  evictable <- Filter(function(e) !isTRUE(e$pinned) && !locked(e), candidates)
  if (!length(evictable)) return(NULL)
  ord <- order(vapply(evictable, function(e) as.numeric(e$accessed_at), numeric(1)))
  evictable <- evictable[ord]

  # Counted over every entry rather than over the eviction candidates, so bytes
  # another package still names are never credited to this sweep.
  refs <- blob_refs()

  out <- list()
  for (e in evictable) {
    if (total <= ceiling_bytes) break
    out[[length(out) + 1L]] <- removal_row(
      e$package, format(e$id), "over cache size ceiling, least recently used", e$path
    )
    total <- total - unshared_bytes(e)

    # Every blob this entry was the last to reach, which for a composed resource
    # is the artefact and whichever of its parts no surviving version still
    # holds. A base declared by a version that stays cached keeps its reference.
    last <- character()
    for (sha in entry_blobs(e)) {
      refs[[sha]] <- (refs[[sha]] %||% 1L) - 1L
      if (refs[[sha]] <= 0L) {
        last <- c(last, sha)
        total <- total - blob_bytes(sha)
      }
    }
    if (!dry_run) {
      drop_cached(e)
      for (sha in last) remove_path(blob_path(sha))
    }
  }
  if (!length(out)) return(NULL)
  do.call(rbind, out)
}

# Bytes nothing declares any more. A blob under an active lock belongs to a
# session that has admitted it and not yet written its entry, so it is live
# even though no index names it yet.
sweep_unreferenced <- function(dry_run) {
  blobs <- all_blobs()
  if (!length(blobs)) return(NULL)
  live <- live_blobs()
  shas <- basename(blobs)
  dead <- blobs[!shas %in% live & !vapply(shas, lock_is_live, logical(1))]
  if (!length(dead)) return(NULL)

  out <- do.call(rbind, lapply(dead, function(b) {
    removal_row(NA_character_, NA_character_, "no declaration references these bytes", b)
  }))
  if (!dry_run) for (b in dead) remove_path(b)
  out
}

blob_refs <- function() {
  refs <- list()
  for (p in list_cached_packages()) {
    for (e in read_index(p)) {
      for (sha in entry_blobs(e)) refs[[sha]] <- (refs[[sha]] %||% 0L) + 1L
    }
  }
  refs
}

blob_bytes <- function(sha) {
  p <- blob_path(sha)
  if (!file.exists(p)) return(0)
  unname(file.info(p)$size)
}

# Keyed on the checksum, the way the acquisition lock is.
locked <- function(entry) lock_is_live(entry$declared_sha256)

# Runs after a successful retrieval. Deliberately narrow: the sweeps that only
# ever remove material which is already useless.
gc_opportunistic <- function(package) {
  tryCatch(
    getaca_clean(package = package, what = c("broken", "temp", "unreferenced"),
                 dry_run = FALSE),
    error = function(e) invisible(NULL)
  )
  invisible(NULL)
}

#' Keep a resource from being collected
#'
#' The entry is found the way [getaca_info()] finds it, so a copy resolved
#' through a remote registry or a pin file can be kept without a network, and
#' an explicit `version` after the declaration that named it is out of reach.
#'
#' @inheritParams getaca_info
#' @param pinned Set `FALSE` to release the pin.
#' @return The updated entry, invisibly.
#' @export
getaca_keep <- function(name, package = NULL, registry = NULL, version = NULL,
                        processed = TRUE, pinned = TRUE, policy = NULL) {
  entry <- getaca_info(name, package = package, registry = registry,
                       version = version, processed = processed,
                       policy = policy)
  if (is.null(entry)) {
    stop(sprintf("getaca: '%s' is not cached, so there is nothing to keep.", name),
         call. = FALSE)
  }
  entry$pinned <- pinned
  invisible(put_entry(entry))
}
