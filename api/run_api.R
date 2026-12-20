# ==============================================================================
# SCRIPT: api/run_api.R
# ROL: Pornește AMBELE servicii dintr-un singur script:
#      1. Server Web OpenLayers (dashboard_urban/) -> http://127.0.0.1:3000/
#      2. API Analitic R Plumber + Swagger UI      -> http://127.0.0.1:8000/
# ==============================================================================

library(plumber)
library(httpuv)
library(later)

# ------------------------------------------------------------------------------
# 1. Detectare automată a rădăcinii proiectului (api/ + dashboard_urban/)
# ------------------------------------------------------------------------------
detect_script_dir <- function() {
  # Cazul 1: Rulat din terminal cu Rscript
  args <- commandArgs(trailingOnly = FALSE)
  file_arg <- grep("^--file=", args, value = TRUE)
  if (length(file_arg) > 0) {
    return(dirname(normalizePath(sub("^--file=", "", file_arg[1]), winslash = "/")))
  }
  # Cazul 2: Rulat cu source(".../api/run_api.R")
  for (i in rev(seq_len(sys.nframe()))) {
    ofile <- tryCatch(sys.frame(i)$ofile, error = function(e) NULL)
    if (!is.null(ofile) && nzchar(ofile)) {
      return(dirname(normalizePath(ofile, winslash = "/")))
    }
  }
  # Cazul 3: Rulat din RStudio (Run / Source)
  if (requireNamespace("rstudioapi", quietly = TRUE) &&
      tryCatch(rstudioapi::isAvailable(), error = function(e) FALSE)) {
    ctx_path <- tryCatch(rstudioapi::getSourceEditorContext()$path, error = function(e) "")
    if (nzchar(ctx_path) && file.exists(ctx_path)) {
      return(dirname(normalizePath(ctx_path, winslash = "/")))
    }
  }
  NULL
}

resolve_project_paths <- function() {
  script_dir <- detect_script_dir()
  root_candidates <- unique(na.omit(c(
    if (!is.null(script_dir)) dirname(script_dir) else NULL,
    script_dir,
    normalizePath(".", winslash = "/", mustWork = FALSE),
    normalizePath("..", winslash = "/", mustWork = FALSE)
  )))

  for (root_cand in root_candidates) {
    api_cand  <- file.path(root_cand, "api")
    dash_cand <- file.path(root_cand, "dashboard_urban")
    if (dir.exists(api_cand) &&
        dir.exists(dash_cand) &&
        file.exists(file.path(api_cand, "plumber.R")) &&
        file.exists(file.path(dash_cand, "index.html"))) {
      return(list(
        project_root  = normalizePath(root_cand, winslash = "/"),
        api_dir       = normalizePath(api_cand, winslash = "/"),
        dashboard_dir = normalizePath(dash_cand, winslash = "/")
      ))
    }
  }

  stop(
    "Nu s-au găsit folderele 'api/' (cu plumber.R) și 'dashboard_urban/' (cu index.html) în rădăcina proiectului.\n",
    "Verifică structura: <radacina>/api/plumber.R și <radacina>/dashboard_urban/index.html."
  )
}

proj_paths    <- resolve_project_paths()
project_root  <- proj_paths$project_root
api_dir       <- proj_paths$api_dir
dashboard_dir <- proj_paths$dashboard_dir

# Verificare rapidă a fișierelor esențiale din dashboard_urban/
required_web_files <- c("index.html", "style.css", "main.js", "osm_buildings.geojson", "osm_roads.geojson")
missing_web_files <- required_web_files[!file.exists(file.path(dashboard_dir, required_web_files))]
if (length(missing_web_files) > 0) {
  stop("Lipsesc fișiere din ", dashboard_dir, ": ", paste(missing_web_files, collapse = ", "))
}

# ------------------------------------------------------------------------------
# 2. Oprire curată a eventualelor servere httpuv rămase active în sesiunea R
# ------------------------------------------------------------------------------
try(httpuv::stopAllServers(), silent = TRUE)

# ------------------------------------------------------------------------------
# 3. Serviciul 1: Server Web static pentru interfața OpenLayers (httpuv)
# ------------------------------------------------------------------------------
get_mime_type <- function(filepath) {
  ext <- tolower(tools::file_ext(filepath))
  switch(
    ext,
    "html"    = "text/html; charset=utf-8",
    "htm"     = "text/html; charset=utf-8",
    "css"     = "text/css; charset=utf-8",
    "js"      = "application/javascript; charset=utf-8",
    "json"    = "application/json; charset=utf-8",
    "geojson" = "application/json; charset=utf-8",
    "png"     = "image/png",
    "jpg"     = "image/jpeg",
    "jpeg"    = "image/jpeg",
    "svg"     = "image/svg+xml",
    "ico"     = "image/x-icon",
    "application/octet-stream"
  )
}

web_app <- list(
  call = function(req) {
    req_path <- req$PATH_INFO
    if (is.null(req_path) || !nzchar(req_path) || req_path == "/") {
      req_path <- "/index.html"
    }

    # Previne path traversal și blochează accesul HTTP direct la scripturile .R / baze de date
    rel_path <- sub("^/+", "", utils::URLdecode(req_path))
    if (grepl("\\.\\.", rel_path) || grepl("\\.(r|sqlite|db|rds|rdata)$", rel_path, ignore.case = TRUE)) {
      return(list(
        status = 403L,
        headers = list("Content-Type" = "text/plain; charset=utf-8"),
        body = "Acces interzis."
      ))
    }

    full_path <- file.path(dashboard_dir, rel_path)
    if (!file.exists(full_path) || dir.exists(full_path)) {
      return(list(
        status = 404L,
        headers = list("Content-Type" = "text/plain; charset=utf-8"),
        body = paste("Fișierul nu a fost găsit:", rel_path)
      ))
    }

    fsize <- file.info(full_path)$size
    raw_bytes <- if (!is.na(fsize) && fsize > 0) readBin(full_path, what = "raw", n = fsize) else raw(0)

    list(
      status = 200L,
      headers = list(
        "Content-Type" = get_mime_type(full_path),
        "Cache-Control" = "no-store, no-cache, must-revalidate",
        "Pragma" = "no-cache",
        "Access-Control-Allow-Origin" = "*"
      ),
      body = raw_bytes
    )
  }
)

# Încearcă portul 3000; dacă e ocupat, trece automat pe un port liber din listă
web_ports <- c(3000L, 3001L, 8080L, 8081L)
web_server <- NULL
web_port <- NA_integer_

for (p in web_ports) {
  srv <- tryCatch(
    httpuv::startServer(host = "127.0.0.1", port = p, app = web_app),
    error = function(e) NULL
  )
  if (!is.null(srv)) {
    web_server <- srv
    web_port <- p
    break
  }
}

if (is.null(web_server)) {
  stop("Nu s-a putut porni serverul web pe niciunul din porturile: ", paste(web_ports, collapse = ", "))
}

# La oprirea scriptului (Stop / Ctrl+C), închide automat și serverul web
on.exit({
  try(httpuv::stopServer(web_server), silent = TRUE)
  message("\n[Cartier Urban Digital] Ambele servicii au fost oprite.")
}, add = TRUE)

# ------------------------------------------------------------------------------
# 4. Serviciul 2: API Analitic R Plumber (portul 8000)
# ------------------------------------------------------------------------------
api_port <- 8000L
Sys.setenv(
  CARTIER_PROJECT_ROOT  = project_root,
  CARTIER_DASHBOARD_DIR = dashboard_dir
)

plumber_file <- file.path(api_dir, "plumber.R")
pr <- plumber::plumb(plumber_file)

web_url     <- sprintf("http://127.0.0.1:%d/", web_port)
api_url     <- sprintf("http://127.0.0.1:%d", api_port)
swagger_url <- sprintf("http://127.0.0.1:%d/__docs__/", api_port)

# Redirect util dacă se accesează rădăcina portului 8000 în browser
pr <- plumber::pr_filter(pr, "root_redirect", function(req, res) {
  if (identical(req$PATH_INFO, "/") || identical(req$PATH_INFO, "/dashboard") || identical(req$PATH_INFO, "/dashboard/")) {
    res$status <- 302
    res$setHeader("Location", web_url)
    return(list())
  }
  plumber::forward()
})

message("=====================================================================")
message("  Cartier Urban Digital - Ambele servicii pornesc din api/run_api.R")
message("  Folder API             : ", api_dir)
message("  Folder WebGIS          : ", dashboard_dir)
message("  1. Hartă + What-If UI  : ", web_url)
message("  2. API R Plumber       : ", api_url)
message("  3. Swagger UI (test)   : ", swagger_url)
message("  Apasă butonul Stop (RStudio) sau Ctrl+C pentru a opri ambele servicii.")
message("=====================================================================")

# Deschide automat aplicația în browser la 1 secundă după ce pornesc serverele
later::later(function() {
  try(utils::browseURL(web_url), silent = TRUE)
}, delay = 1)

# Pornirea Plumber menține activă bucla httpuv pentru AMBELE servere (3000 + 8000)
tryCatch(
  pr$run(host = "127.0.0.1", port = api_port, swagger = TRUE),
  error = function(e) {
    stop(
      "Nu s-a putut porni API-ul Plumber pe portul ", api_port, ": ", conditionMessage(e), "\n",
      "Verifică dacă nu rulează deja o altă instanță pe portul ", api_port, " și oprește-o înainte de a relua."
    )
  }
)
