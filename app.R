# ==============================================================================
# SCRIPT: app.R (Shiny Web App - Smart Environment Detection with UI Prompt)
# ROL: Sincronizare locală (PostgreSQL -> SQLite & GeoJSON) și publicare hibridă Posit Cloud
# AUTOR: Senior R Developer & Data GIS Engineer
# ==============================================================================

# 1. Încărcare pachete necesare
library(shiny)
library(leaflet)
library(sf)
library(RSQLite)
library(htmltools)

# 2. Logică Smart de detectare a mediului (Local vs Production/Posit)
is_local <- interactive() && requireNamespace("RPostgres", quietly = TRUE) && requireNamespace("DBI", quietly = TRUE)

# Cale relativă pentru SQLite (necesară pentru compatibilitatea cu Posit Cloud)
data_dir <- file.path("Data")
sqlite_path <- file.path(data_dir, "cartier_digital.sqlite")
if (!dir.exists(data_dir)) dir.create(data_dir, recursive = TRUE)

# Cale relativă pentru exportul GeoJSON utilizat de dashboard-ul What-If
geojson_dir <- file.path("dashboard_urban")
geojson_b_path <- file.path(geojson_dir, "osm_buildings.geojson")
geojson_r_path <- file.path(geojson_dir, "osm_roads.geojson")

# 3. Definire UI (Interfața Utilizator)
ui <- fluidPage(
  tags$head(
    tags$style(HTML("
      .leaflet-tooltip { animation: delayShow 0s 1s forwards !important; visibility: hidden; }
      @keyframes delayShow { to { visibility: visible; } }
      .status-box { background-color: #f8f9fa; padding: 15px; margin-bottom: 15px; border-radius: 5px; border-left: 5px solid #2c3e50; font-size: 16px; font-weight: bold; }
    "))
  ),
  titlePanel(uiOutput("app_title")),
  uiOutput("app_body")
)

# 4. Definire Logică Server
server <- function(input, output, session) {
  
  # Reactive values pentru stocarea datelor
  rv <- reactiveValues(sf_b = NULL, sf_r = NULL, sursa_text = "Se inițializează...")
  
  # Funcție pentru încărcarea din SQLite (folosită ca fallback sau în producție)
  load_from_sqlite <- function() {
    if (file.exists(sqlite_path)) {
      rv$sf_b <- st_read(sqlite_path, layer = "osm_buildings", quiet = TRUE)
      rv$sf_r <- st_read(sqlite_path, layer = "osm_roads", quiet = TRUE)
      rv$sursa_text <- ifelse(is_local, "SQLite (Fallback Local)", "SQLite (Posit Cloud)")
    } else {
      rv$sf_b <- NULL
      rv$sf_r <- NULL
      rv$sursa_text <- "SQLite indisponibil"
      showNotification(
        paste("Fișierul SQLite lipsește:", sqlite_path),
        type = "error",
        duration = NULL
      )
    }
  }
  
  if (is_local) {
    # --- MEDIU LOCAL: Conectare PostgreSQL & Sincronizare Export SQLite/GeoJSON ---
    showModal(modalDialog(
      title = "Pre-Flight Initialization: Sincronizare PostgreSQL",
      textInput("host", "Server:", value = "127.0.0.1"),
      textInput("port", "Port:", value = "5432"),
      textInput("dbname", "Baza de date:", value = "webgis"),
      textInput("user", "Username:", value = "postgres"),
      passwordInput("password", "Parola:"), 
      footer = tagList(
        actionButton("connect_pg", "Sincronizează & Încarcă Harta", class = "btn-primary", icon = icon("sync"))
      ),
      easyClose = FALSE, fade = TRUE
    ))
    
    observeEvent(input$connect_pg, {
      req(input$host, input$dbname, input$user, input$password)
      id_notif <- showNotification("Se extrag datele din PostgreSQL și se exportă...", duration = NULL, type = "message")
      
      tryCatch({
        con_pg <- DBI::dbConnect(RPostgres::Postgres(),
                                 host = input$host,
                                 port = input$port,
                                 dbname = input$dbname,
                                 user = input$user,
                                 password = input$password) 
        
        query_b <- "SELECT name, arie_sol, regim_inaltime, nr_locuitori, \"GEOMETRY\" AS geom FROM public.osm_buildings WHERE name IS NOT NULL;"
        query_r <- "SELECT name, capacitate_trafic, geometry AS geom FROM public.osm_roads WHERE name IS NOT NULL;"
        
        sf_b_temp <- st_read(con_pg, query = query_b, geometry_column = "geom", quiet = TRUE)
        sf_r_temp <- st_read(con_pg, query = query_r, geometry_column = "geom", quiet = TRUE)
        
        DBI::dbDisconnect(con_pg)
        
        # Export forțat (suprascriere) în SQLite
        if (file.exists(sqlite_path)) file.remove(sqlite_path)
        st_write(sf_b_temp, dsn = sqlite_path, layer = "osm_buildings", driver = "SQLite", append = FALSE, quiet = TRUE)
        st_write(sf_r_temp, dsn = sqlite_path, layer = "osm_roads", driver = "SQLite", append = FALSE, quiet = TRUE)
        
        # Asigurare existență folder destinație și export forțat (suprascriere) în GeoJSON
        if (!dir.exists(geojson_dir)) dir.create(geojson_dir, recursive = TRUE)
        if (file.exists(geojson_b_path)) file.remove(geojson_b_path)
        if (file.exists(geojson_r_path)) file.remove(geojson_r_path)
        st_write(sf_b_temp, dsn = geojson_b_path, driver = "GeoJSON", append = FALSE, quiet = TRUE)
        st_write(sf_r_temp, dsn = geojson_r_path, driver = "GeoJSON", append = FALSE, quiet = TRUE)
        
        # Salvăm în reactive values pentru afișare
        rv$sf_b <- sf_b_temp
        rv$sf_r <- sf_r_temp
        rv$sursa_text <- "PostgreSQL (Sincronizat Local)"
        
        removeModal()
        removeNotification(id_notif)
        showNotification(paste("Sincronizare SQLite și export GeoJSON complet în:", geojson_dir), type = "message")
        
      }, error = function(e) {
        removeNotification(id_notif)
        showNotification(paste("A eșuat conectarea la PostgreSQL local:", e$message), type = "error", duration = 10)
        # Fallback de siguranță: dacă eșuează Postgres, încearcă să citească din SQLite dacă există
        removeModal()
        load_from_sqlite()
      })
    })
  } else {
    # --- MEDIU PRODUCȚIE (Posit Cloud): Încărcare directă din SQLite ---
    load_from_sqlite()
  }
  
  output$app_title <- renderUI({
    sprintf("Cartier Digital - Vizualizare GIS (Sursă: %s)", rv$sursa_text)
  })
  
  output$app_body <- renderUI({
    req(rv$sf_b, rv$sf_r)
    fluidRow(
      column(12,
             div(class = "status-box", 
                 sprintf("Model Digital încărcat. Structuri procesate: %s clădiri | %s străzi.", 
                         format(nrow(rv$sf_b), big.mark = ","), 
                         format(nrow(rv$sf_r), big.mark = ","))),
             leafletOutput("map", height = "75vh")
      )
    )
  })
  
  # Funcții helper pentru culori graduale (optimizare GIS)
  pal_trafic <- colorNumeric(palette = "YlOrRd", domain = NULL)
  pal_populatie <- colorNumeric(palette = "Purples", domain = NULL)
  
  output$map <- renderLeaflet({
    req(rv$sf_b, rv$sf_r)
    
    # Creare Pop-up-uri detaliate folosind HTML
    popup_roads <- sprintf("<b>Nume Strada:</b> %s<br><b>Capacitate Trafic (masini/h):</b> %s", 
                           rv$sf_r$name, 
                           ifelse(is.na(rv$sf_r$capacitate_trafic), "Necunoscut", rv$sf_r$capacitate_trafic))
    
    popup_buildings <- sprintf("<b>Nume Clădire:</b> %s<br><b>Arie Sol:</b> %s mp<br><b>Regim Înălțime:</b> %s etaje<br><b>Locuitori:</b> %s", 
                               rv$sf_b$name, 
                               ifelse(is.na(rv$sf_b$arie_sol), "-", rv$sf_b$arie_sol),
                               ifelse(is.na(rv$sf_b$regim_inaltime), "-", rv$sf_b$regim_inaltime),
                               ifelse(is.na(rv$sf_b$nr_locuitori), "-", rv$sf_b$nr_locuitori))
    
    # Construcția hărții cu simbologie graduală
    leaflet() %>%
      addProviderTiles(providers$Esri.WorldImagery, group = "Satelit") %>%
      
      # Layer Clădiri
      addPolygons(data = rv$sf_b, 
                  group = "Clădiri",
                  fillColor = ~pal_populatie(nr_locuitori),
                  weight = 1,
                  color = "white",
                  fillOpacity = 0.8,
                  label = lapply(popup_buildings, HTML),
                  labelOptions = labelOptions(style = list("font-weight" = "normal", padding = "8px"), textsize = "13px"),
                  highlightOptions = highlightOptions(weight = 3, color = "#FFF", bringToFront = TRUE)) %>%
      
      # Layer Drumuri
      addPolylines(data = rv$sf_r, 
                   group = "Drumuri",
                   color = ~pal_trafic(capacitate_trafic),
                   weight = 4,
                   opacity = 0.9,
                   label = lapply(popup_roads, HTML),
                   labelOptions = labelOptions(style = list("font-weight" = "normal", padding = "8px"), textsize = "13px"),
                   highlightOptions = highlightOptions(weight = 6, color = "#FFF", bringToFront = TRUE)) %>%
      
      # Legende vizuale
      addLegend("bottomright", pal = pal_populatie, values = rv$sf_b$nr_locuitori, title = "Populație Clădire", group = "Clădiri") %>%
      addLegend("bottomleft", pal = pal_trafic, values = rv$sf_r$capacitate_trafic, title = "Trafic (Mașini/h)", group = "Drumuri") %>%
      
      addLayersControl(
        baseGroups = c("Satelit"),
        overlayGroups = c("Clădiri", "Drumuri"),
        options = layersControlOptions(collapsed = FALSE)
      )
  })
}

shinyApp(ui, server)
