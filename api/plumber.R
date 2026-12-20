# ==============================================================================
# SCRIPT: api/plumber.R
# ROL: API REST analitic What-If pentru proiectul Cartier Urban Digital
# ENDPOINT PRINCIPAL: POST /simulare-trafic
# ==============================================================================

library(plumber)
library(sf)
library(jsonlite)
library(geojsonsf)
library(RSQLite)

# Dezactivăm s2 pentru operații GEOS planare rapide în CRS metric (EPSG:3844)
sf::sf_use_s2(FALSE)

# ==============================================================================
# 1. Starea internă (cache în memorie pentru procesare on-the-fly)
# ==============================================================================
api_state <- new.env(parent = emptyenv())
api_state$crs_metric <- 3844  # Pulkovo 1942(58) / Stereo 70 (metri)

resolve_data_paths <- function() {
  env_root <- Sys.getenv("CARTIER_PROJECT_ROOT", "")
  env_dash <- Sys.getenv("CARTIER_DASHBOARD_DIR", "")

  root_dirs <- unique(Filter(function(x) nzchar(x) && dir.exists(x), c(
    env_root,
    if (nzchar(env_dash)) dirname(env_dash) else "",
    normalizePath(".", winslash = "/", mustWork = FALSE),
    normalizePath("..", winslash = "/", mustWork = FALSE)
  )))

  dash_dirs <- unique(Filter(function(x) nzchar(x) && dir.exists(x), c(
    env_dash,
    file.path(root_dirs, "dashboard_urban"),
    normalizePath(".", winslash = "/", mustWork = FALSE)
  )))

  sqlite_candidates <- unique(c(
    file.path(root_dirs, "Data", "cartier_digital.sqlite"),
    "Data/cartier_digital.sqlite",
    "../Data/cartier_digital.sqlite"
  ))

  sqlite_path <- NULL
  for (p in sqlite_candidates) {
    if (file.exists(p)) {
      sqlite_path <- normalizePath(p, winslash = "/")
      break
    }
  }

  geojson_b <- NULL
  geojson_r <- NULL
  for (d in dash_dirs) {
    fb <- file.path(d, "osm_buildings.geojson")
    fr <- file.path(d, "osm_roads.geojson")
    if (file.exists(fb) && file.exists(fr)) {
      geojson_b <- normalizePath(fb, winslash = "/")
      geojson_r <- normalizePath(fr, winslash = "/")
      break
    }
  }

  list(
    sqlite_path = sqlite_path,
    geojson_b = geojson_b,
    geojson_r = geojson_r
  )
}

load_spatial_data <- function() {
  paths <- resolve_data_paths()

  sf_b <- NULL
  sf_r <- NULL
  sursa <- NULL

  # Prioritate 1: PostGIS (doar dacă variabilele de mediu sunt configurate explicit)
  if (nzchar(Sys.getenv("PGDATABASE")) && requireNamespace("RPostgres", quietly = TRUE) &&
      requireNamespace("DBI", quietly = TRUE)) {
    tryCatch({
      con <- DBI::dbConnect(
        RPostgres::Postgres(),
        host     = Sys.getenv("PGHOST", "127.0.0.1"),
        port     = as.integer(Sys.getenv("PGPORT", "5432")),
        dbname   = Sys.getenv("PGDATABASE"),
        user     = Sys.getenv("PGUSER", "postgres"),
        password = Sys.getenv("PGPASSWORD", "")
      )
      on.exit(DBI::dbDisconnect(con), add = TRUE)
      sf_b <- sf::st_read(
        con,
        query = "SELECT name, arie_sol, regim_inaltime, nr_locuitori, \"GEOMETRY\" AS geom FROM public.osm_buildings WHERE name IS NOT NULL;",
        geometry_column = "geom",
        quiet = TRUE
      )
      sf_r <- sf::st_read(
        con,
        query = "SELECT name, capacitate_trafic, geometry AS geom FROM public.osm_roads WHERE name IS NOT NULL;",
        geometry_column = "geom",
        quiet = TRUE
      )
      sursa <- "PostgreSQL/PostGIS"
    }, error = function(e) {
      message("Fallback de la PostGIS: ", e$message)
    })
  }

  # Prioritate 2: SQLite sincronizat din app.R
  if (is.null(sf_b) && !is.null(paths$sqlite_path)) {
    sf_b <- sf::st_read(paths$sqlite_path, layer = "osm_buildings", quiet = TRUE)
    sf_r <- sf::st_read(paths$sqlite_path, layer = "osm_roads", quiet = TRUE)
    sursa <- "SQLite (Data/cartier_digital.sqlite)"
  }

  # Prioritate 3: GeoJSON local din dashboard_urban/
  if (is.null(sf_b) && !is.null(paths$geojson_b) && !is.null(paths$geojson_r)) {
    sf_b <- sf::st_read(paths$geojson_b, quiet = TRUE)
    sf_r <- sf::st_read(paths$geojson_r, quiet = TRUE)
    sursa <- "GeoJSON (dashboard_urban/)"
  }

  if (is.null(sf_b) || is.null(sf_r)) {
    stop("Nu s-au găsit straturile osm_buildings și osm_roads în PostGIS, SQLite sau GeoJSON.")
  }

  # Curățare atribute numerice și reproiectare în EPSG:3844 (Stereo 70)
  sf_b$nr_locuitori      <- suppressWarnings(as.numeric(sf_b$nr_locuitori))
  sf_b$arie_sol          <- suppressWarnings(as.numeric(sf_b$arie_sol))
  sf_b$regim_inaltime    <- suppressWarnings(as.numeric(sf_b$regim_inaltime))
  sf_r$capacitate_trafic <- suppressWarnings(as.numeric(sf_r$capacitate_trafic))

  # Aliniere capacitate 200 -> 250 conform regulilor cartografice
  sf_r$capacitate_trafic <- ifelse(
    !is.na(sf_r$capacitate_trafic) & sf_r$capacitate_trafic == 200,
    250,
    sf_r$capacitate_trafic
  )

  if (is.na(sf::st_crs(sf_b))) sf::st_crs(sf_b) <- 4326
  if (is.na(sf::st_crs(sf_r))) sf::st_crs(sf_r) <- 4326

  sf_b <- sf::st_zm(sf_b, drop = TRUE, what = "ZM")
  sf_r <- sf::st_zm(sf_r, drop = TRUE, what = "ZM")

  api_state$buildings_m     <- sf::st_make_valid(sf::st_transform(sf_b, api_state$crs_metric))
  api_state$roads_m         <- sf::st_make_valid(sf::st_transform(sf_r, api_state$crs_metric))
  api_state$sursa           <- sursa
  api_state$loaded_at       <- format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")
  api_state$total_cladiri   <- nrow(api_state$buildings_m)
  api_state$total_locuitori <- sum(api_state$buildings_m$nr_locuitori, na.rm = TRUE)

  message(sprintf(
    "[API Cartier Digital] Date încărcate din %s: %d clădiri (%d locuitori), %d segmente stradale.",
    sursa, api_state$total_cladiri, round(api_state$total_locuitori), nrow(api_state$roads_m)
  ))
}

# Încărcare automată la pornirea API-ului
load_spatial_data()

# Helper rapid și sigur: sf -> string GeoJSON valid în EPSG:4326 (evită alterarea prin auto_unbox)
sf_to_geojson_str <- function(sf_obj) {
  if (is.null(sf_obj) || nrow(sf_obj) == 0) {
    return('{"type":"FeatureCollection","features":[]}')
  }
  sf_clean <- sf::st_zm(sf_obj, drop = TRUE, what = "ZM")
  sf_wgs84 <- sf::st_transform(sf_clean, 4326)
  tryCatch(
    as.character(geojsonsf::sf_geojson(sf_wgs84)),
    error = function(e) {
      tmp <- tempfile(fileext = ".geojson")
      on.exit(unlink(tmp), add = TRUE)
      sf::st_write(sf_wgs84, tmp, driver = "GeoJSON", quiet = TRUE, delete_dsn = TRUE)
      paste(readLines(tmp, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
    }
  )
}

# Helper conversie sigură boolean
parse_bool <- function(val, default = FALSE) {
  if (is.null(val) || length(val) == 0) return(default)
  if (is.logical(val)) return(isTRUE(val[1]))
  tolower(trimws(as.character(val[1]))) %in% c("true", "1", "t", "yes", "da")
}

# Helper parsare coordonate linie desenată pe hartă [[lon, lat], ...]
parse_drawn_line <- function(raw_coords, crs_metric) {
  if (is.null(raw_coords) || length(raw_coords) < 2) return(NULL)
  mat <- NULL
  if (is.matrix(raw_coords) && ncol(raw_coords) >= 2) {
    mat <- matrix(suppressWarnings(as.numeric(raw_coords[, 1:2, drop = FALSE])), ncol = 2)
  } else if (is.data.frame(raw_coords) && ncol(raw_coords) >= 2) {
    mat <- cbind(suppressWarnings(as.numeric(raw_coords[[1]])), suppressWarnings(as.numeric(raw_coords[[2]])))
  } else if (is.list(raw_coords)) {
    pts <- lapply(raw_coords, function(p) {
      v <- suppressWarnings(as.numeric(unlist(p)))
      if (length(v) >= 2 && !any(is.na(v[1:2]))) v[1:2] else NULL
    })
    pts <- Filter(Negate(is.null), pts)
    if (length(pts) >= 2) mat <- do.call(rbind, pts)
  }
  if (is.null(mat) || nrow(mat) < 2 || any(is.na(mat))) return(NULL)

  line_wgs84 <- sf::st_sf(
    name = "Traseu desenat pe hartă",
    capacitate_trafic = NA_real_,
    geometry = sf::st_sfc(sf::st_linestring(mat), crs = 4326)
  )
  sf::st_make_valid(sf::st_transform(line_wgs84, crs_metric))
}

# ==============================================================================
# 2. Configurare API & Filtru CORS
# ==============================================================================

#* @apiTitle Cartier Urban Digital - API Analitic What-If
#* @apiDescription Serviciu REST geospațial pentru simulări de trafic, zone tampon (buffer), calcul proporțional al locuitorilor și benzi de distanță.
#* @apiVersion 2.1.1

#* Activează CORS pentru cereri cross-origin din OpenLayers / RStudio Preview / Shiny / Swagger
#* @filter cors
function(req, res) {
  res$setHeader("Access-Control-Allow-Origin", "*")
  res$setHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
  res$setHeader("Access-Control-Allow-Headers", "Content-Type, Authorization")

  if (req$REQUEST_METHOD == "OPTIONS") {
    res$status <- 200
    return(list())
  }
  plumber::forward()
}

# ==============================================================================
# 3. Endpoint-uri Utilitare
# ==============================================================================

#* Verifică starea API-ului și metadatele straturilor încărcate în memorie
#* @serializer unboxedJSON
#* @get /health
function() {
  list(
    status = "ok",
    sursa_date = api_state$sursa,
    crs_calcul = paste0("EPSG:", api_state$crs_metric),
    incarcat_la = api_state$loaded_at,
    inventar = list(
      total_cladiri = api_state$total_cladiri,
      total_locuitori = round(api_state$total_locuitori),
      total_segmente_strazi = nrow(api_state$roads_m)
    )
  )
}

#* Returnează lista arterelor unice și intervalul capacității de trafic (pentru filtre UI)
#* @serializer unboxedJSON
#* @get /strazi
function() {
  nume_unice <- sort(unique(na.omit(api_state$roads_m$name)))
  caps <- na.omit(api_state$roads_m$capacitate_trafic)
  list(
    nr_strazi_unice = length(nume_unice),
    capacitate_min = min(caps),
    capacitate_max = max(caps),
    strazi = I(nume_unice)
  )
}

#* Reîncarcă straturile spațiale în memorie după o sincronizare nouă din app.R
#* @serializer unboxedJSON
#* @post /reload
function() {
  load_spatial_data()
  list(
    status = "reloaded",
    sursa_date = api_state$sursa,
    incarcat_la = api_state$loaded_at
  )
}

# ==============================================================================
# 4. Endpoint Principal What-If: POST /simulare-trafic
# ==============================================================================

#* Calculează on-the-fly un buffer spațial pe rețeaua stradală (sau pe un traseu desenat) și evaluează clădirile/locuitorii afectați pe 3 benzi de distanță
#* @param buffer_m:numeric Raza zonei de influență în metri (10 - 2000).
#* @param mod_selectie:string Modul de selecție: "nume", "clasa" sau "desen".
#* @param nume_strazi:string Nume stradă sau mai multe separate prin virgulă (ex: Bulevardul Dacia).
#* @param clasa_drum:string Clasa drumului pentru mod_selectie="clasa": "toate", "primar", "secundar", "tertiar", "rezidential", "majore".
#* @param capacitate_min:numeric Capacitate minimă trafic în vehicule/h (opțional).
#* @param factor_trafic:numeric Factor scenariu trafic (0 = închidere, 0.5 = -50%, 1.0 = normal, 1.25 = +25%).
#* @param mod_locuitori:string Metoda de numărare: "proportional" (cu aria din zonă) sau "integral" (toți locuitorii clădirii atinse).
#* @param potrivire_exacta:logical Potrivire exactă pe numele străzii (true/false).
#* @param include_lista_cladiri:logical Include lista clădirilor afectate în JSON (true/false).
#* @param include_geometrii:logical Include geometriile GeoJSON pentru hartă (true/false).
#* @serializer unboxedJSON
#* @post /simulare-trafic
function(req, res,
         buffer_m = 100,
         mod_selectie = "nume",
         nume_strazi = NULL,
         clasa_drum = NULL,
         capacitate_min = NULL,
         factor_trafic = 0,
         mod_locuitori = "proportional",
         potrivire_exacta = FALSE,
         include_lista_cladiri = FALSE,
         include_geometrii = FALSE) {
  t_start <- proc.time()[["elapsed"]]

  # 1. Citire unificată: suportă atât Swagger UI, cât și JSON body (fetch / curl)
  body <- req$body
  if ((is.null(body) || length(body) == 0) && !is.null(req$postBody) && nzchar(req$postBody)) {
    body <- tryCatch(jsonlite::fromJSON(req$postBody, simplifyVector = FALSE), error = function(e) list())
  }
  if (is.null(body) || !is.list(body)) body <- list()

  resolve_arg <- function(arg_val, key) {
    if (!is.null(body[[key]])) return(body[[key]])
    arg_val
  }

  buffer_raw        <- resolve_arg(buffer_m, "buffer_m")
  mod_sel_raw       <- resolve_arg(mod_selectie, "mod_selectie")
  nume_strazi_raw   <- resolve_arg(nume_strazi, "nume_strazi")
  clasa_drum_raw    <- resolve_arg(clasa_drum, "clasa_drum")
  capacitate_raw    <- resolve_arg(capacitate_min, "capacitate_min")
  factor_raw        <- resolve_arg(factor_trafic, "factor_trafic")
  mod_loc_raw       <- resolve_arg(mod_locuitori, "mod_locuitori")
  potrivire_raw     <- resolve_arg(potrivire_exacta, "potrivire_exacta")
  lista_cladiri_raw <- resolve_arg(include_lista_cladiri, "include_lista_cladiri")
  geometrii_raw     <- resolve_arg(include_geometrii, "include_geometrii")
  linie_desen_raw   <- body$linie_desenata

  # 2. Validare și normalizare parametri
  buffer_m_val <- suppressWarnings(as.numeric(unlist(buffer_raw)[1]))
  if (is.na(buffer_m_val) || buffer_m_val <= 0 || buffer_m_val > 2000) {
    res$status <- 400
    return(list(status = "error", mesaj = "Parametrul 'buffer_m' trebuie să fie între 1 și 2000 (metri)."))
  }

  factor_trafic_val <- suppressWarnings(as.numeric(unlist(factor_raw)[1]))
  if (is.na(factor_trafic_val) || factor_trafic_val < 0 || factor_trafic_val > 10) {
    res$status <- 400
    return(list(status = "error", mesaj = "Parametrul 'factor_trafic' trebuie să fie între 0 (închidere) și 10."))
  }

  capacitate_min_val <- NULL
  if (!is.null(capacitate_raw) && length(capacitate_raw) > 0 &&
      nzchar(trimws(as.character(unlist(capacitate_raw)[1])))) {
    capacitate_min_val <- suppressWarnings(as.numeric(unlist(capacitate_raw)[1]))
    if (is.na(capacitate_min_val) || capacitate_min_val < 0) {
      res$status <- 400
      return(list(status = "error", mesaj = "Parametrul 'capacitate_min' trebuie să fie >= 0."))
    }
  }

  mod_sel_val <- tolower(trimws(as.character(unlist(mod_sel_raw)[1])))
  if (!mod_sel_val %in% c("nume", "clasa", "desen")) mod_sel_val <- "nume"

  mod_loc_val <- tolower(trimws(as.character(unlist(mod_loc_raw)[1])))
  if (!mod_loc_val %in% c("proportional", "integral")) mod_loc_val <- "proportional"

  clasa_val <- if (!is.null(clasa_drum_raw) && length(clasa_drum_raw) > 0) {
    tolower(trimws(as.character(unlist(clasa_drum_raw)[1])))
  } else {
    ""
  }

  nume_strazi_vec <- if (!is.null(nume_strazi_raw) && length(nume_strazi_raw) > 0) {
    vals <- unlist(strsplit(as.character(unlist(nume_strazi_raw)), "[,;]"))
    vals <- trimws(vals)
    vals[nzchar(vals)]
  } else {
    character(0)
  }

  potrivire_exacta_val      <- parse_bool(potrivire_raw, FALSE)
  include_lista_cladiri_val <- parse_bool(lista_cladiri_raw, FALSE)
  include_geometrii_val     <- parse_bool(geometrii_raw, FALSE)

  # 3. Selecția geometriei sursă (străzi după nume / clasă sau linie desenată)
  roads_sel <- NULL

  if (mod_sel_val == "desen") {
    drawn_sf <- parse_drawn_line(linie_desen_raw, api_state$crs_metric)
    if (is.null(drawn_sf)) {
      res$status <- 400
      return(list(
        status = "error",
        mesaj = "Desenează mai întâi o linie (cel puțin 2 puncte) pe hartă înainte de a rula simularea."
      ))
    }
    roads_sel <- drawn_sf

    coridor_desen <- sf::st_buffer(sf::st_geometry(drawn_sf), dist = 15)
    idx_near <- lengths(sf::st_intersects(api_state$roads_m, coridor_desen)) > 0
    near_roads <- api_state$roads_m[idx_near, ]
    trafic_caps <- if (nrow(near_roads) > 0) na.omit(near_roads$capacitate_trafic) else numeric(0)
  } else {
    roads_sel <- api_state$roads_m

    if (mod_sel_val == "nume" && length(nume_strazi_vec) > 0) {
      if (potrivire_exacta_val) {
        idx_name <- tolower(roads_sel$name) %in% tolower(nume_strazi_vec)
      } else {
        pattern <- paste(gsub("([.|()\\^{}+$*?]|\\[|\\])", "\\\\\\1", nume_strazi_vec), collapse = "|")
        idx_name <- grepl(pattern, roads_sel$name, ignore.case = TRUE)
      }
      roads_sel <- roads_sel[idx_name, ]
    }

    if (mod_sel_val == "clasa" && nzchar(clasa_val) && clasa_val != "toate") {
      cap <- roads_sel$capacitate_trafic
      idx_cls <- switch(
        clasa_val,
        "primar"      = !is.na(cap) & cap >= 2000,
        "secundar"    = !is.na(cap) & cap >= 1000 & cap < 2000,
        "tertiar"     = !is.na(cap) & cap >= 500  & cap < 1000,
        "rezidential" = !is.na(cap) & cap >= 200  & cap < 500,
        "majore"      = !is.na(cap) & cap >= 1000,
        rep(TRUE, nrow(roads_sel))
      )
      roads_sel <- roads_sel[idx_cls, ]
    }

    if (!is.null(capacitate_min_val)) {
      roads_sel <- roads_sel[!is.na(roads_sel$capacitate_trafic) &
                             roads_sel$capacitate_trafic >= capacitate_min_val, ]
    }

    if (nrow(roads_sel) == 0) {
      res$status <- 404
      return(list(
        status = "not_found",
        mesaj = "Nicio stradă nu corespunde criteriilor de filtrare specificate."
      ))
    }

    trafic_caps <- na.omit(roads_sel$capacitate_trafic)
  }

  # 4. Calcul spațial on-the-fly în EPSG:3844 (Stereo 70)
  roads_union <- sf::st_union(sf::st_geometry(roads_sel))
  buffer_geom <- sf::st_make_valid(sf::st_buffer(roads_union, dist = buffer_m_val, nQuadSegs = 12))
  buffer_sf   <- sf::st_sf(
    buffer_m = buffer_m_val,
    factor_trafic = factor_trafic_val,
    geometry = buffer_geom
  )

  # Intersecție spațială clădiri vs. buffer
  idx_afectate <- lengths(sf::st_intersects(api_state$buildings_m, buffer_sf)) > 0
  cladiri_afectate <- api_state$buildings_m[idx_afectate, ]

  # Calcul proporțional vs. integral + benzi de distanță (0-R/3, R/3-2R/3, 2R/3-R)
  b1 <- round(buffer_m_val / 3)
  b2 <- round(2 * buffer_m_val / 3)
  b3 <- round(buffer_m_val)
  band_labels <- c(
    paste0("0–", b1, " m"),
    paste0(b1, "–", b2, " m"),
    paste0(b2, "–", b3, " m")
  )

  if (nrow(cladiri_afectate) > 0) {
    arie_totala <- as.numeric(sf::st_area(cladiri_afectate))

    if (mod_loc_val == "proportional") {
      fractie_arie <- vapply(seq_len(nrow(cladiri_afectate)), function(i) {
        at <- arie_totala[i]
        if (is.na(at) || at <= 0) return(1)
        inter <- tryCatch(
          suppressWarnings(sf::st_intersection(sf::st_geometry(cladiri_afectate)[i], buffer_geom)),
          error = function(e) NULL
        )
        if (is.null(inter) || length(inter) == 0) return(0)
        ai <- sum(as.numeric(sf::st_area(inter)), na.rm = TRUE)
        min(1, max(0, ai / at))
      }, numeric(1))

      keep_overlap <- fractie_arie > 0
      cladiri_afectate <- cladiri_afectate[keep_overlap, ]
      fractie_arie     <- fractie_arie[keep_overlap]
    } else {
      fractie_arie <- rep(1, nrow(cladiri_afectate))
    }
  }

  if (nrow(cladiri_afectate) > 0) {
    loc_orig <- ifelse(is.na(cladiri_afectate$nr_locuitori), 0, cladiri_afectate$nr_locuitori)
    dist_mat <- sf::st_distance(sf::st_geometry(cladiri_afectate), roads_union)
    dist_m   <- apply(matrix(as.numeric(dist_mat), nrow = nrow(cladiri_afectate)), 1, min)
    banda_idx <- ifelse(dist_m <= b1, 1L, ifelse(dist_m <= b2, 2L, 3L))

    cladiri_afectate$fractie_in_zona    <- round(fractie_arie, 4)
    cladiri_afectate$locuitori_afectati <- loc_orig * fractie_arie
    cladiri_afectate$distanta_m         <- round(dist_m, 1)
    cladiri_afectate$banda_idx          <- banda_idx
    cladiri_afectate$banda_eticheta     <- band_labels[banda_idx]
  } else {
    banda_idx <- integer(0)
  }

  benzi_distanta <- lapply(1:3, function(b) {
    sub_idx <- which(banda_idx == b)
    list(
      banda = b,
      eticheta = band_labels[b],
      cladiri = length(sub_idx),
      locuitori = if (length(sub_idx) > 0) round(sum(cladiri_afectate$locuitori_afectati[sub_idx], na.rm = TRUE)) else 0
    )
  })

  # 5. Agregarea indicatorilor urbanistici și de trafic
  nr_cladiri_afectate   <- nrow(cladiri_afectate)
  nr_locuitori_afectati <- if (nr_cladiri_afectate > 0) sum(cladiri_afectate$locuitori_afectati, na.rm = TRUE) else 0
  arie_sol_afectata_mp  <- if (nr_cladiri_afectate > 0) sum(cladiri_afectate$arie_sol * cladiri_afectate$fractie_in_zona, na.rm = TRUE) else 0

  lungime_strazi_km <- round(as.numeric(sum(sf::st_length(roads_sel))) / 1000, 2)
  arie_buffer_mp    <- round(as.numeric(sf::st_area(buffer_sf)), 1)

  trafic_mediu_initial   <- if (length(trafic_caps) == 0) NA_real_ else round(mean(trafic_caps, na.rm = TRUE))
  trafic_mediu_simulat   <- if (is.na(trafic_mediu_initial)) NA_real_ else round(trafic_mediu_initial * factor_trafic_val)
  trafic_de_redistribuit <- if (is.na(trafic_mediu_initial)) NA_real_ else round(abs(trafic_mediu_initial - trafic_mediu_simulat))
  variatie_trafic        <- if (is.na(trafic_mediu_initial)) NA_real_ else round(trafic_mediu_simulat - trafic_mediu_initial)

  pct_cladiri   <- if (api_state$total_cladiri > 0) round((nr_cladiri_afectate / api_state$total_cladiri) * 100, 2) else 0
  pct_locuitori <- if (api_state$total_locuitori > 0) round((nr_locuitori_afectati / api_state$total_locuitori) * 100, 2) else 0

  # 6. Construirea răspunsului JSON
  raspuns <- list(
    status = "ok",
    timp_executie_ms = round((proc.time()[["elapsed"]] - t_start) * 1000),
    scenariu = list(
      buffer_m = buffer_m_val,
      mod_selectie = mod_sel_val,
      nume_strazi = if (length(nume_strazi_vec) > 0) I(nume_strazi_vec) else NULL,
      clasa_drum = if (nzchar(clasa_val)) clasa_val else NULL,
      capacitate_min = capacitate_min_val,
      factor_trafic = factor_trafic_val,
      mod_locuitori = mod_loc_val,
      crs_calcul = paste0("EPSG:", api_state$crs_metric)
    ),
    indicatori = list(
      nr_segmente_strazi_selectate = nrow(roads_sel),
      strazi_unice_selectate = length(unique(na.omit(roads_sel$name))),
      lungime_strazi_km = lungime_strazi_km,
      arie_buffer_mp = arie_buffer_mp,
      arie_buffer_ha = round(arie_buffer_mp / 10000, 3),
      nr_cladiri_afectate = nr_cladiri_afectate,
      procent_cladiri_afectate = pct_cladiri,
      nr_locuitori_afectati = round(nr_locuitori_afectati),
      procent_locuitori_afectati = pct_locuitori,
      arie_sol_afectata_mp = round(arie_sol_afectata_mp, 1),
      trafic_mediu_initial = trafic_mediu_initial,
      trafic_mediu_simulat = trafic_mediu_simulat,
      trafic_de_redistribuit = trafic_de_redistribuit,
      variatie_trafic = variatie_trafic
    ),
    benzi_distanta = benzi_distanta
  )

  if (include_lista_cladiri_val) {
    cols_disponibile <- intersect(
      c("name", "nr_locuitori", "locuitori_afectati", "fractie_in_zona", "distanta_m", "banda_eticheta", "arie_sol", "regim_inaltime"),
      names(cladiri_afectate)
    )
    raspuns$cladiri_afectate <- sf::st_drop_geometry(cladiri_afectate)[, cols_disponibile, drop = FALSE]
  }

  if (include_geometrii_val) {
    cladiri_export <- if (nr_cladiri_afectate > 0) {
      cladiri_afectate[, intersect(
        c("name", "nr_locuitori", "locuitori_afectati", "fractie_in_zona", "distanta_m", "banda_idx", "banda_eticheta"),
        names(cladiri_afectate)
      )]
    } else {
      NULL
    }
    if (!is.null(cladiri_export)) {
      cladiri_export$locuitori_afectati <- round(cladiri_export$locuitori_afectati)
    }

    raspuns$geometrii <- list(
      buffer_geojson = sf_to_geojson_str(buffer_sf),
      strazi_selectate_geojson = sf_to_geojson_str(roads_sel[, intersect(c("name", "capacitate_trafic"), names(roads_sel))]),
      cladiri_afectate_geojson = sf_to_geojson_str(cladiri_export)
    )
  }

  raspuns
}
