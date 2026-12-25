#' Unpack an archive or a compressed file
#'
#' A stock [processor()] for the transformation almost every declaration of an
#' archive wants: extract it, once, into its own cache slot. `getaca()` then
#' returns the unpacked directory, and `processed = FALSE` still returns the
#' archive it was built from.
#'
#' `format = "auto"` reads the format from the cached file's name: `.zip`;
#' `.tar`, `.tar.gz`, `.tgz`, `.tar.bz2`, `.tbz2`, `.tar.xz` and `.txz`; and
#' the single-file compressions `.gz`, `.bz2` and `.xz`. Name the format
#' instead for an archive whose file name does not carry one.
#'
#' A compressed single file is written under its own name with the compression
#' extension removed, so `backbone-2026-06.csv.gz` unpacks to
#' `backbone-2026-06.csv`. Archives keep the layout they were packed with. A
#' file whose content is not in the compression its name or `format` states is
#' an error, and so is extracting a member whose path climbs out of the
#' directory through `..`.
#'
#' The id encodes the settings, because the id is what the cache slot and the
#' registry manifest are keyed on: `unpack()` is `"unpack"`, `unpack("zip")` is
#' `"unpack-zip"`, and naming `members` appends a digest of them. Two records
#' asking for different subsets therefore cannot land in one slot.
#'
#' @param format One of `"auto"`, `"zip"`, `"tar"`, `"gzip"`, `"bzip2"` or
#'   `"xz"`. `"tar"` covers the compressed tarballs; `"gzip"`, `"bzip2"` and
#'   `"xz"` are for a single compressed file.
#' @param members Optional character vector of paths inside the archive to
#'   extract, instead of all of it. A name that ends a directory extracts
#'   everything under it. A name matching nothing in the archive is an error.
#'   Not applicable to a single compressed file.
#'
#' @return An object of class `getaca_processor`, for `resource(processor = )`.
#' @seealso [processor()] to write your own, [resource()] to attach one.
#' @export
#'
#' @examples
#' unpack()
#' unpack("zip")
#' unpack("zip", members = "backbone/names.csv")
#'
#' resource("backbone", "2026-06",
#'          urls      = "https://example.org/backbone-2026-06.zip",
#'          sha256    = strrep("9f", 32),
#'          processor = unpack())
unpack <- function(format = c("auto", "zip", "tar", "gzip", "bzip2", "xz"),
                   members = NULL) {
  format <- match.arg(format)
  members <- check_members(members, format)
  processor(unpack_id(format, members), function(input, output_dir) {
    unpack_run(input, output_dir, format, members)
  })
}

check_members <- function(members, format) {
  if (is.null(members)) return(NULL)
  if (!is.character(members) || !length(members) || anyNA(members) ||
      !all(nzchar(members))) {
    stop("getaca: `members` must be a character vector of names inside the archive.",
         call. = FALSE)
  }
  if (format %in% names(COMPRESSIONS)) {
    stop(sprintf(
      "getaca: `members` does not apply to format '%s', which holds a single file.",
      format), call. = FALSE)
  }
  sort(unique(members))
}

# The single-file compressions: how each is read, and the bytes a file of that
# kind opens with. xzfile() reads the older lzma container too.
COMPRESSIONS <- list(
  gzip  = list(open = gzfile, magic = list(c(0x1f, 0x8b))),
  bzip2 = list(open = bzfile, magic = list(c(0x42, 0x5a, 0x68))),
  xz    = list(open = xzfile, magic = list(c(0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00),
                                           c(0x5d, 0x00, 0x00)))
)

# The id keys the processed slot and renders into the registry manifest, so it
# has to separate settings that produce different bytes and to be the same on
# every machine. Member order does not reach the result, so it is sorted away
# before the digest rather than making two spellings of one subset disagree.
unpack_id <- function(format, members) {
  parts <- "unpack"
  if (!identical(format, "auto")) parts <- c(parts, format)
  if (!is.null(members)) {
    digest <- sha256_bytes(charToRaw(paste0(members, collapse = "\n")))
    parts <- c(parts, substr(digest, 1L, 8L))
  }
  paste(parts, collapse = "-")
}

unpack_run <- function(input, output_dir, format, members) {
  format <- if (identical(format, "auto")) detect_format(input) else format
  if (format %in% names(COMPRESSIONS)) {
    decompress_file(input, output_dir, format)
  } else if (identical(format, "zip")) {
    unpack_zip(input, output_dir, members)
  } else {
    unpack_tar(input, output_dir, members)
  }
}

# A compressed tarball is a tarball: the compression is how it travelled and
# untar() reads it either way, so .tar.gz resolves to "tar" rather than "gzip".
# The bare compressions are therefore only reached by a name that no tar
# extension claimed first.
detect_format <- function(path) {
  name <- tolower(basename(path))
  if (grepl("\\.zip$", name)) return("zip")
  if (grepl("\\.(tar|tgz|tbz|tbz2|txz)$", name)) return("tar")
  if (grepl("\\.tar\\.(gz|bz2|xz)$", name)) return("tar")
  if (grepl("\\.gz$", name))  return("gzip")
  if (grepl("\\.bz2$", name)) return("bzip2")
  if (grepl("\\.xz$", name))  return("xz")
  stop(sprintf(
    paste0("getaca: unpack() cannot tell the format of '%s' from its name.\n",
           "  Name it: unpack(format = \"zip\"), or one of %s."),
    basename(path),
    paste(sprintf("\"%s\"", c("tar", "gzip", "bzip2", "xz")), collapse = ", ")
  ), call. = FALSE)
}

unpack_zip <- function(input, output_dir, members) {
  listed <- run_unzip(input, list = TRUE)$Name
  wanted <- expand_members(listed, members, input)
  run_unzip(input, files = wanted, exdir = output_dir)
  output_dir
}

# unzip() reports an archive it could not read, or a member it could not
# write, as a warning and returns. Left as one, the processed slot would be
# recorded as complete while holding nothing, or part of what was asked for.
# Its one warning about an extraction that did complete concerns a "../"
# member, which expand_members() has refused by then.
run_unzip <- function(input, ...) {
  failed <- function(cond) {
    stop(sprintf("getaca: extracting '%s' failed: %s.",
                 basename(input), conditionMessage(cond)), call. = FALSE)
  }
  tryCatch(utils::unzip(input, ...), warning = failed, error = failed)
}

# R's own tar reader decompresses gzip, bzip2 and xz through its connections, so
# extraction does not depend on which compressors the system tar can call.
unpack_tar <- function(input, output_dir, members) {
  listed <- utils::untar(input, list = TRUE, tar = "internal")
  wanted <- expand_members(listed, members, input)
  status <- utils::untar(input, files = wanted, exdir = output_dir,
                         tar = "internal")
  if (!identical(as.integer(status), 0L)) {
    stop(sprintf("getaca: extracting '%s' failed with status %s.",
                 basename(input), status), call. = FALSE)
  }
  output_dir
}

# A member naming a directory takes everything under it, which is what a caller
# asking for one subtree of a large archive means. A member matching nothing is
# an error rather than an empty result: the alternative is a processed slot that
# looks complete and holds nothing, which no later verification would catch,
# since getaca hashes the archive and never reads what came out of it.
expand_members <- function(available, members, input) {
  if (is.null(members)) {
    refuse_climbing(available, input)
    return(NULL)
  }
  hits <- lapply(members, function(member) {
    prefix <- sub("/+$", "", member)
    available[available == member |
                startsWith(available, paste0(prefix, "/"))]
  })
  empty <- members[lengths(hits) == 0L]
  if (length(empty)) {
    stop(sprintf("getaca: '%s' names nothing in '%s'.",
                 empty[1], basename(input)), call. = FALSE)
  }
  wanted <- unique(unlist(hits, use.names = FALSE))
  refuse_climbing(wanted, input)
  wanted
}

# A member whose path climbs out of the output directory. untar() refuses one,
# and what unzip() does with it depends on the R version, so extracting it
# would let one processor id stand for different trees.
refuse_climbing <- function(wanted, input) {
  climbing <- wanted[grepl("(^|[/\\\\])\\.\\.([/\\\\]|$)", wanted)]
  if (!length(climbing)) return(invisible(NULL))
  stop(sprintf(paste0(
    "getaca: '%s' in '%s' points outside the directory it is unpacked into.\n",
    "  Name the members to extract instead: unpack(members = ...)."),
    climbing[1], basename(input)), call. = FALSE)
}

# Streamed rather than read whole: these are the files that are too big to ship
# in a package, and a decompressed copy of one need never be in memory at once.
#
# R's connections do not refuse a file of another kind: gzfile() passes a plain
# one through unchanged, and bzfile() and xzfile() warn and deliver nothing. A
# warning while reading likewise means the output is not what was packed.
decompress_file <- function(input, output_dir, format) {
  check_compression(input, format)
  output <- file.path(output_dir, decompressed_name(input))
  withCallingHandlers(
    copy_decompressed(input, output, COMPRESSIONS[[format]]$open),
    warning = function(w) {
      stop(sprintf("getaca: decompressing '%s' failed: %s.",
                   basename(input), conditionMessage(w)), call. = FALSE)
    }
  )
  output
}

check_compression <- function(input, format) {
  found <- compression_of(input)
  if (identical(found, format)) return(invisible(NULL))
  stop(sprintf(
    "getaca: '%s' is not a %s file; its content is %s.%s",
    basename(input), format,
    if (is.na(found)) "in none of the compressions unpack() reads" else paste0(found, " data"),
    if (is.na(found)) "" else sprintf("\n  Name it: unpack(format = \"%s\").", found)
  ), call. = FALSE)
}

compression_of <- function(path) {
  opening <- as.integer(readBin(path, "raw", 6L))
  matches <- vapply(COMPRESSIONS, function(kind) {
    any(vapply(kind$magic, function(magic) {
      identical(utils::head(opening, length(magic)), as.integer(magic))
    }, logical(1)))
  }, logical(1))
  if (any(matches)) names(COMPRESSIONS)[matches][1] else NA_character_
}

copy_decompressed <- function(input, output, opener) {
  from <- opener(input, "rb")
  on.exit(close(from), add = TRUE)
  to <- file(output, "wb")
  on.exit(close(to), add = TRUE)

  repeat {
    chunk <- readBin(from, "raw", 1024L * 1024L)
    if (!length(chunk)) break
    writeBin(chunk, to)
  }
  invisible(output)
}

decompressed_name <- function(input) {
  name <- basename(input)
  sub("\\.(gz|bz2|xz)$", "", name, ignore.case = TRUE)
}
