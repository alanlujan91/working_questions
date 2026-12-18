# The local preview (scripts/preview.R) must ship every site script renderer.js calls into. renderer.js attaches its
# PNG buttons through window.MacroDeskPng (public/site/png-export.js) while it renders, so a page that loads renderer.js
# without png-export.js throws on the first chart and draws none.

suppressPackageStartupMessages({ library(testthat) })
ROOT <- Sys.getenv("DASH_ROOT", unset = normalizePath("."))
preview <- paste(readLines(file.path(ROOT, "collections/jobs/scripts/preview.R"), warn = FALSE), collapse = "\n")

test_that("renderer.js still depends on png-export.js", {
  renderer <- paste(readLines(file.path(ROOT, "public/site/renderer.js"), warn = FALSE), collapse = "\n")
  expect_true(grepl("MacroDeskPng", renderer, fixed = TRUE))
})

test_that("preview copies png-export.js from public/site", {
  copy_list <- regmatches(preview, regexpr('for \\(f in c\\([^\n]*', preview))
  expect_true(grepl('"png-export.js"', copy_list, fixed = TRUE))
  expect_true(file.exists(file.path(ROOT, "public/site/png-export.js")))
})

test_that("preview loads png-export.js before renderer.js", {
  srcs <- regmatches(preview, gregexpr('<script src="assets/[^"]+"', preview))[[1]]
  srcs <- sub('^<script src="assets/', "", sub('"$', "", srcs))
  expect_true("png-export.js" %in% srcs)
  expect_lt(match("png-export.js", srcs), match("renderer.js", srcs))
})
