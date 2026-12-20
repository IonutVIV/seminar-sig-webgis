document.addEventListener('DOMContentLoaded', () => {
    // Permite suprascriere prin ?api=http://... sau conectare automată la API-ul Plumber (port 8000)
    const urlParams = new URLSearchParams(window.location.search);
    const customApi = urlParams.get('api');
    const isServedByPlumber = window.location.pathname.startsWith('/dashboard');
    const API_BASE_URL = customApi
        ? customApi.replace(/\/+$/, '')
        : (isServedByPlumber ? '' : 'http://127.0.0.1:8000');
    const API_DISPLAY_URL = API_BASE_URL || window.location.origin;

    // 0. Auto-montare panou What-If (și pop-up) dacă index.html din folder este o versiune mai veche
    function ensureWhatIfPanel() {
        const existingPanel = document.getElementById('whatif-panel');
        const hasFullMarkup = existingPanel &&
            document.getElementById('redraw-btn') &&
            document.getElementById('scenario-select') &&
            document.getElementById('residents-mode-select') &&
            document.getElementById('bands-tbody');

        if (!hasFullMarkup) {
            if (existingPanel) existingPanel.remove();
            const wrapper = document.createElement('div');
            wrapper.innerHTML = `<aside id="whatif-panel" class="whatif-panel">
        <div class="whatif-header">
            <h2>Simulare what-if</h2>
            <button id="toggle-panel" class="icon-btn" title="Restrânge / Extinde panoul">−</button>
        </div>

        <div id="whatif-body" class="whatif-body">
            <!-- Status conexiune API -->
            <div id="api-status" class="api-pill api-checking">Se verifică conexiunea API...</div>

            <!-- Mod selecție străzi -->
            <div class="form-group">
                <label class="group-title">Ce străzi?</label>
                <div class="radio-group">
                    <label class="radio-option">
                        <input type="radio" name="selection-mode" value="nume" checked>
                        <span>După nume</span>
                    </label>
                    <label class="radio-option">
                        <input type="radio" name="selection-mode" value="clasa">
                        <span>După clasă</span>
                    </label>
                    <label class="radio-option">
                        <input type="radio" name="selection-mode" value="desen">
                        <span>Desenez pe hartă</span>
                    </label>
                </div>
            </div>

            <!-- Filtru: După nume -->
            <div id="mode-nume-group" class="form-group">
                <label for="street-input" class="group-title">Stradă</label>
                <input type="text" id="street-input" list="streets-datalist" placeholder="Ex: Bulevardul Dacia" autocomplete="off">
                <datalist id="streets-datalist"></datalist>
                <p class="hint-text">Sau dă clic pe o stradă din hartă.</p>
            </div>

            <!-- Filtru: După clasă -->
            <div id="mode-clasa-group" class="form-group hidden">
                <label for="class-select" class="group-title">Clasă de drum</label>
                <select id="class-select">
                    <option value="majore" selected>Artere majore (Primar + Secundar, ≥ 1000 veh/h)</option>
                    <option value="primar">Primar (≥ 2000 veh/h)</option>
                    <option value="secundar">Secundar (1000–1999 veh/h)</option>
                    <option value="tertiar">Terțiar (500–999 veh/h)</option>
                    <option value="rezidential">Rezidențial (200–499 veh/h)</option>
                    <option value="toate">Toate străzile din cartier</option>
                </select>
            </div>

            <!-- Filtru: Desenez pe hartă -->
            <div id="mode-desen-group" class="form-group hidden">
                <div class="draw-box">
                    <p id="draw-status-text" class="hint-text" style="margin:0;">
                        Dă clic pe hartă pentru a trasa coridorul (dublu-clic pentru a finaliza linia).
                    </p>
                    <button type="button" id="redraw-btn" class="btn-outline">Retrasează linia</button>
                </div>
            </div>

            <!-- Slider: Raza zonei de influență -->
            <div class="form-group">
                <label for="buffer-slider" class="group-title">
                    Raza zonei de influență: <span id="buffer-value">100 m</span>
                </label>
                <input type="range" id="buffer-slider" class="slider-red" min="10" max="300" step="5" value="100">
            </div>

            <!-- Scenariu trafic -->
            <div class="form-group">
                <label for="scenario-select" class="group-title">Scenariu</label>
                <select id="scenario-select">
                    <option value="0" data-label="închidere" selected>Închidere (0%)</option>
                    <option value="0.5" data-label="restricționare (-50%)">Restricționare (-50%)</option>
                    <option value="1" data-label="trafic actual (100%)">Trafic actual (100%)</option>
                    <option value="1.25" data-label="creștere moderată (+25%)">Creștere moderată (+25%)</option>
                    <option value="1.5" data-label="creștere ridicată (+50%)">Creștere ridicată (+50%)</option>
                    <option value="2" data-label="dublare trafic (+100%)">Dublare trafic (+100%)</option>
                </select>
            </div>

            <!-- Metoda de numărare a locuitorilor -->
            <div class="form-group">
                <label for="residents-mode-select" class="group-title">Cum număr locuitorii</label>
                <select id="residents-mode-select">
                    <option value="proportional" selected>Proporțional cu aria din zonă</option>
                    <option value="integral">Toți locuitorii clădirii atinse</option>
                </select>
            </div>

            <!-- Butoane acțiune -->
            <div class="btn-row">
                <button type="button" id="run-sim-btn" class="btn-primary">Rulează simularea</button>
                <button type="button" id="reset-sim-btn" class="btn-secondary">Șterge</button>
            </div>

            <div id="sim-error" class="sim-error hidden"></div>

            <!-- Rezultate simulare -->
            <div id="results-section" class="results-section hidden">
                <p id="scenario-summary" class="scenario-summary"></p>

                <!-- Carduri KPI 2x2 -->
                <div class="kpi-grid">
                    <div class="kpi-card">
                        <strong id="kpi-residents" class="kpi-value">-</strong>
                        <span class="kpi-sub">locuitori afectați</span>
                    </div>
                    <div class="kpi-card">
                        <strong id="kpi-buildings" class="kpi-value">-</strong>
                        <span class="kpi-sub">clădiri</span>
                    </div>
                    <div class="kpi-card">
                        <strong id="kpi-traffic-change" class="kpi-value kpi-value-sm">-</strong>
                        <span class="kpi-sub">vehicule/h (medie pe stradă)</span>
                    </div>
                    <div class="kpi-card">
                        <strong id="kpi-traffic-delta" class="kpi-value kpi-value-sm">-</strong>
                        <span id="kpi-traffic-delta-label" class="kpi-sub">vehicule/h de redistribuit</span>
                    </div>
                </div>

                <!-- Tabel benzi de distanță -->
                <table class="bands-table">
                    <thead>
                        <tr>
                            <th>Distanță</th>
                            <th class="num">Clădiri</th>
                            <th class="num">Locuitori</th>
                        </tr>
                    </thead>
                    <tbody id="bands-tbody"></tbody>
                </table>

                <!-- Notă metodologică -->
                <p id="methodology-note" class="methodology-note"></p>
            </div>
        </div>
    </aside>`;
            if (wrapper.firstElementChild) {
                document.body.appendChild(wrapper.firstElementChild);
            }
        }

        if (!document.getElementById('popup')) {
            const pop = document.createElement('div');
            pop.id = 'popup';
            pop.className = 'ol-popup';
            pop.innerHTML = '<div id="popup-content"></div>';
            document.body.appendChild(pop);
        }
    }

    ensureWhatIfPanel();

    // 1. Referințe DOM
    const popupContainer = document.getElementById('popup');
    const popupContent = document.getElementById('popup-content');

    const apiStatusEl = document.getElementById('api-status');
    const togglePanelBtn = document.getElementById('toggle-panel');
    const whatifBody = document.getElementById('whatif-body');

    const modeRadios = document.querySelectorAll('input[name="selection-mode"]');
    const modeNumeGroup = document.getElementById('mode-nume-group');
    const modeClasaGroup = document.getElementById('mode-clasa-group');
    const modeDesenGroup = document.getElementById('mode-desen-group');

    const streetInput = document.getElementById('street-input');
    const streetsDatalist = document.getElementById('streets-datalist');
    const classSelect = document.getElementById('class-select');
    const drawStatusText = document.getElementById('draw-status-text');
    const redrawBtn = document.getElementById('redraw-btn');

    const bufferSlider = document.getElementById('buffer-slider');
    const bufferValueEl = document.getElementById('buffer-value');
    const scenarioSelect = document.getElementById('scenario-select');
    const residentsModeSelect = document.getElementById('residents-mode-select');

    const runSimBtn = document.getElementById('run-sim-btn');
    const resetSimBtn = document.getElementById('reset-sim-btn');
    const simErrorEl = document.getElementById('sim-error');

    const resultsSection = document.getElementById('results-section');
    const scenarioSummaryEl = document.getElementById('scenario-summary');
    const kpiResidentsEl = document.getElementById('kpi-residents');
    const kpiBuildingsEl = document.getElementById('kpi-buildings');
    const kpiTrafficChangeEl = document.getElementById('kpi-traffic-change');
    const kpiTrafficDeltaEl = document.getElementById('kpi-traffic-delta');
    const kpiTrafficDeltaLabelEl = document.getElementById('kpi-traffic-delta-label');
    const bandsTbody = document.getElementById('bands-tbody');
    const methodologyNoteEl = document.getElementById('methodology-note');

    const popupOverlay = new ol.Overlay({
        element: popupContainer,
        positioning: 'bottom-center',
        stopEvent: false,
        offset: [0, -12]
    });

    // Culorile celor 3 benzi de distanță (hartă + legendă tabel)
    const BAND_COLORS = {
        1: { fill: 'rgba(153, 27, 27, 0.85)', stroke: '#450a0a', swatch: '#991b1b' },
        2: { fill: 'rgba(220, 38, 38, 0.78)', stroke: '#7f1d1d', swatch: '#dc2626' },
        3: { fill: 'rgba(248, 113, 113, 0.72)', stroke: '#991b1b', swatch: '#f87171' }
    };

    let currentMode = 'nume';
    let drawnCoordsWgs84 = null;
    let drawInteraction = null;
    let apiConnected = false;

    // ==========================================================================
    // 2. Stilizare Străzi și Clădiri (reguli cartografice)
    // ==========================================================================
    function getTrafficCapacity(feature) {
        const highway = feature.get('highway');
        if (highway) {
            if (highway === 'primary') return 2000;
            if (highway === 'secondary') return 1000;
            if (highway === 'tertiary') return 500;
            if (highway === 'residential' || highway === 'unclassified') return 250;
            return 50;
        }

        const existingCap = Number(feature.get('capacitate_trafic'));
        if (!isNaN(existingCap) && existingCap > 0) {
            if (existingCap === 200) return 250;
            return existingCap;
        }
        return 50;
    }

    function styleRoads(feature) {
        const trafic = getTrafficCapacity(feature);
        let strokeColor = '#94a3b8';
        let strokeWidth = 1.5;

        if (trafic >= 2000) {
            strokeColor = '#b91c1c';
            strokeWidth = 4.5;
        } else if (trafic >= 1000) {
            strokeColor = '#ea580c';
            strokeWidth = 3.5;
        } else if (trafic >= 500) {
            strokeColor = '#f59e0b';
            strokeWidth = 2.5;
        } else if (trafic >= 250) {
            strokeColor = '#eab308';
            strokeWidth = 2.0;
        }

        return new ol.style.Style({
            stroke: new ol.style.Stroke({
                color: strokeColor,
                width: strokeWidth
            })
        });
    }

    function styleBuildings(feature) {
        const locuitori = Number(feature.get('nr_locuitori')) || 0;
        let fillColor;

        if (locuitori <= 25) {
            fillColor = 'rgba(168, 221, 181, 0.8)';
        } else if (locuitori <= 75) {
            fillColor = 'rgba(67, 162, 202, 0.8)';
        } else {
            fillColor = 'rgba(8, 104, 172, 0.8)';
        }

        return new ol.style.Style({
            fill: new ol.style.Fill({ color: fillColor }),
            stroke: new ol.style.Stroke({
                color: 'rgba(15, 23, 42, 0.5)',
                width: 1
            })
        });
    }

    function styleAffectedBuildings(feature) {
        const banda = Number(feature.get('banda_idx')) || 2;
        const c = BAND_COLORS[banda] || BAND_COLORS[2];
        return new ol.style.Style({
            fill: new ol.style.Fill({ color: c.fill }),
            stroke: new ol.style.Stroke({ color: c.stroke, width: 1.3 })
        });
    }

    // Stil evidențiere străzi selectate (violet cu halo alb)
    const selectedRoadsStyle = [
        new ol.style.Style({
            stroke: new ol.style.Stroke({ color: '#ffffff', width: 7.5 })
        }),
        new ol.style.Style({
            stroke: new ol.style.Stroke({ color: '#7c3aed', width: 4.5 })
        })
    ];

    // ==========================================================================
    // 3. Straturi vectoriale de bază + straturi dinamice What-If
    // ==========================================================================
    const buildingsLayer = new ol.layer.Vector({
        source: new ol.source.Vector({
            url: './osm_buildings.geojson',
            format: new ol.format.GeoJSON()
        }),
        style: styleBuildings
    });

    const roadsLayer = new ol.layer.Vector({
        source: new ol.source.Vector({
            url: './osm_roads.geojson',
            format: new ol.format.GeoJSON()
        }),
        style: styleRoads
    });

    const bufferSource = new ol.source.Vector();
    const affectedBuildingsSource = new ol.source.Vector();
    const selectedRoadsSource = new ol.source.Vector();
    const drawSource = new ol.source.Vector();

    const bufferLayer = new ol.layer.Vector({
        source: bufferSource,
        style: new ol.style.Style({
            fill: new ol.style.Fill({ color: 'rgba(239, 68, 68, 0.14)' }),
            stroke: new ol.style.Stroke({
                color: '#dc2626',
                width: 2,
                lineDash: [10, 6]
            })
        })
    });

    const affectedBuildingsLayer = new ol.layer.Vector({
        source: affectedBuildingsSource,
        style: styleAffectedBuildings
    });

    const selectedRoadsLayer = new ol.layer.Vector({
        source: selectedRoadsSource,
        style: selectedRoadsStyle
    });

    const drawLayer = new ol.layer.Vector({
        source: drawSource,
        style: selectedRoadsStyle
    });

    // ==========================================================================
    // 4. Inițializarea hărții OpenLayers
    // ==========================================================================
    const map = new ol.Map({
        target: 'map',
        layers: [
            new ol.layer.Tile({ source: new ol.source.OSM() }),
            buildingsLayer,
            bufferLayer,
            affectedBuildingsLayer,
            roadsLayer,
            selectedRoadsLayer,
            drawLayer
        ],
        overlays: [popupOverlay],
        view: new ol.View({
            center: ol.proj.fromLonLat([26.1025, 44.4268]),
            zoom: 14,
            minZoom: 3,
            maxZoom: 20
        })
    });

    buildingsLayer.getSource().once('change', () => {
        if (buildingsLayer.getSource().getState() === 'ready') {
            const extent = buildingsLayer.getSource().getExtent();
            if (!ol.extent.isEmpty(extent)) {
                map.getView().fit(extent, { padding: [50, 380, 50, 50], maxZoom: 17, duration: 800 });
            }
        }
    });

    // ==========================================================================
    // 5. Interacțiune desenare coridor pe hartă ("Desenez pe hartă")
    // ==========================================================================
    function enableDrawMode() {
        disableDrawMode();
        drawInteraction = new ol.interaction.Draw({
            source: drawSource,
            type: 'LineString'
        });

        drawInteraction.on('drawstart', () => {
            drawSource.clear();
            drawnCoordsWgs84 = null;
        });

        drawInteraction.on('drawend', (evt) => {
            const geom3857 = evt.feature.getGeometry();
            const geom4326 = geom3857.clone().transform('EPSG:3857', 'EPSG:4326');
            drawnCoordsWgs84 = geom4326.getCoordinates();
            drawStatusText.textContent = `Linie trasată (${drawnCoordsWgs84.length} puncte). Se rulează simularea...`;
            ruleazaSimulare();
        });

        map.addInteraction(drawInteraction);
    }

    function disableDrawMode() {
        if (drawInteraction) {
            map.removeInteraction(drawInteraction);
            drawInteraction = null;
        }
    }

    function setSelectionMode(mode) {
        currentMode = mode;
        modeNumeGroup.classList.toggle('hidden', mode !== 'nume');
        modeClasaGroup.classList.toggle('hidden', mode !== 'clasa');
        modeDesenGroup.classList.toggle('hidden', mode !== 'desen');

        if (mode === 'desen') {
            enableDrawMode();
        } else {
            disableDrawMode();
            drawSource.clear();
            drawnCoordsWgs84 = null;
        }
    }

    modeRadios.forEach((radio) => {
        radio.addEventListener('change', (e) => {
            if (e.target.checked) setSelectionMode(e.target.value);
        });
    });

    redrawBtn.addEventListener('click', () => {
        drawSource.clear();
        drawnCoordsWgs84 = null;
        drawStatusText.textContent = 'Dă clic pe hartă pentru a trasa coridorul (dublu-clic pentru a finaliza linia).';
        enableDrawMode();
    });

    // ==========================================================================
    // 6. Interactivitate hartă (Hover Pop-up + Click direct pe stradă)
    // ==========================================================================
    map.on('pointermove', (evt) => {
        if (evt.dragging || currentMode === 'desen') {
            popupOverlay.setPosition(undefined);
            return;
        }

        let foundFeature = null;
        let foundLayer = null;

        map.forEachFeatureAtPixel(evt.pixel, (feature, layer) => {
            if (layer === bufferLayer || layer === drawLayer) return false;
            foundFeature = feature;
            foundLayer = layer;
            return true;
        });

        if (foundFeature) {
            map.getTargetElement().style.cursor = 'pointer';
            const nume = foundFeature.get('name') || 'Fără denumire';

            if (foundLayer === affectedBuildingsLayer) {
                const locAfectati = foundFeature.get('locuitori_afectati') ?? foundFeature.get('nr_locuitori') ?? 0;
                const distM = foundFeature.get('distanta_m');
                const bandaEt = foundFeature.get('banda_eticheta') || '';
                popupContent.innerHTML = `
                    <div class="popup-header">🏢 ${nume}</div>
                    <div class="popup-metric">
                        <span>Locuitori în zonă:</span>
                        <span class="popup-badge">${Number(locAfectati).toLocaleString('ro-RO')} loc.</span>
                    </div>
                    ${distM !== undefined ? `<div class="popup-metric"><span>Distanță arteră:</span><strong>${distM} m (${bandaEt})</strong></div>` : ''}
                    <span class="popup-badge popup-badge-impact">În zona de influență What-If</span>
                `;
            } else if (foundLayer === buildingsLayer) {
                const nrLocuitori = foundFeature.get('nr_locuitori') ?? 0;
                popupContent.innerHTML = `
                    <div class="popup-header">🏢 ${nume}</div>
                    <div class="popup-metric">
                        <span>Estimare locuitori:</span>
                        <span class="popup-badge">${Number(nrLocuitori).toLocaleString('ro-RO')} loc.</span>
                    </div>
                `;
            } else if (foundLayer === roadsLayer || foundLayer === selectedRoadsLayer) {
                const capTrafic = getTrafficCapacity(foundFeature);
                popupContent.innerHTML = `
                    <div class="popup-header">🛣️ ${nume}</div>
                    <div class="popup-metric">
                        <span>Capacitate trafic:</span>
                        <span class="popup-badge">${capTrafic.toLocaleString('ro-RO')} veh/h</span>
                    </div>
                `;
            }

            popupOverlay.setPosition(evt.coordinate);
        } else {
            map.getTargetElement().style.cursor = '';
            popupOverlay.setPosition(undefined);
        }
    });

    // Click pe o stradă din hartă -> selectează strada în modul "După nume" și rulează simularea
    map.on('singleclick', (evt) => {
        if (currentMode === 'desen') return;

        map.forEachFeatureAtPixel(evt.pixel, (feature, layer) => {
            if (layer === roadsLayer || layer === selectedRoadsLayer) {
                const roadName = feature.get('name');
                if (roadName) {
                    const numeRadio = document.querySelector('input[name="selection-mode"][value="nume"]');
                    if (numeRadio) numeRadio.checked = true;
                    setSelectionMode('nume');
                    streetInput.value = roadName;
                    ruleazaSimulare();
                }
                return true;
            }
            return false;
        });
    });

    // ==========================================================================
    // 7. Conectare API R Plumber (cu reconectare automată) & Simulare What-If
    // ==========================================================================
    async function initApiConnection() {
        try {
            const [healthRes, straziRes] = await Promise.all([
                fetch(`${API_BASE_URL}/health`, { cache: 'no-store' }),
                fetch(`${API_BASE_URL}/strazi`, { cache: 'no-store' })
            ]);

            if (!healthRes.ok) throw new Error('API indisponibil');
            await healthRes.json();

            apiConnected = true;
            apiStatusEl.textContent = `API conectat (${API_DISPLAY_URL})`;
            apiStatusEl.className = 'api-pill api-online';

            if (straziRes.ok) {
                const straziData = await straziRes.json();
                const lista = Array.isArray(straziData.strazi) ? straziData.strazi : [];
                streetsDatalist.innerHTML = '';
                lista.forEach((nume) => {
                    const opt = document.createElement('option');
                    opt.value = nume;
                    streetsDatalist.appendChild(opt);
                });
            }
        } catch (err) {
            apiConnected = false;
            apiStatusEl.textContent = 'API deconectat (pornește run_api.R)';
            apiStatusEl.className = 'api-pill api-offline';
            setTimeout(() => {
                if (!apiConnected) initApiConnection();
            }, 4000);
        }
    }

    function showError(msg) {
        simErrorEl.textContent = msg;
        simErrorEl.classList.remove('hidden');
    }

    function clearError() {
        simErrorEl.textContent = '';
        simErrorEl.classList.add('hidden');
    }

    function readGeoJsonSafe(format, geoObj) {
        if (!geoObj) return [];
        const parsed = typeof geoObj === 'string' ? JSON.parse(geoObj) : geoObj;
        if (!parsed) return [];
        if (parsed.type === 'FeatureCollection') {
            if (!Array.isArray(parsed.features) || parsed.features.length === 0) return [];
            return format.readFeatures(parsed, {
                dataProjection: 'EPSG:4326',
                featureProjection: 'EPSG:3857'
            });
        }
        if (parsed.type === 'Feature') {
            return [format.readFeature(parsed, {
                dataProjection: 'EPSG:4326',
                featureProjection: 'EPSG:3857'
            })];
        }
        return [];
    }

    async function ruleazaSimulare() {
        clearError();

        const payload = {
            buffer_m: Number(bufferSlider.value),
            mod_selectie: currentMode,
            factor_trafic: Number(scenarioSelect.value),
            mod_locuitori: residentsModeSelect.value,
            include_geometrii: true,
            include_lista_cladiri: false
        };

        if (currentMode === 'nume') {
            const q = streetInput.value.trim();
            if (!q) {
                showError('Introdu numele unei străzi sau dă clic pe o stradă de pe hartă.');
                return;
            }
            payload.nume_strazi = [q];
        } else if (currentMode === 'clasa') {
            payload.clasa_drum = classSelect.value;
        } else if (currentMode === 'desen') {
            if (!drawnCoordsWgs84 || drawnCoordsWgs84.length < 2) {
                showError('Desenează mai întâi o linie pe hartă (dublu-clic pentru finalizare).');
                return;
            }
            payload.linie_desenata = drawnCoordsWgs84;
        }

        runSimBtn.disabled = true;
        runSimBtn.textContent = 'Se calculează...';

        try {
            const response = await fetch(`${API_BASE_URL}/simulare-trafic`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });

            const rawText = await response.text();
            let data;
            try {
                data = JSON.parse(rawText);
            } catch (parseErr) {
                throw new Error(`Răspuns invalid de la API (HTTP ${response.status}): ${rawText.slice(0, 140)}`);
            }

            if (!response.ok) {
                throw new Error(data.mesaj || data.error || `Eroare HTTP ${response.status} la calculul simulării.`);
            }

            const geojsonFormat = new ol.format.GeoJSON();
            bufferSource.clear();
            affectedBuildingsSource.clear();
            selectedRoadsSource.clear();

            if (data.geometrii) {
                bufferSource.addFeatures(readGeoJsonSafe(geojsonFormat, data.geometrii.buffer_geojson));
                affectedBuildingsSource.addFeatures(readGeoJsonSafe(geojsonFormat, data.geometrii.cladiri_afectate_geojson));
                selectedRoadsSource.addFeatures(readGeoJsonSafe(geojsonFormat, data.geometrii.strazi_selectate_geojson));
            }

            // Actualizare rezumat narativ și KPI
            const ind = data.indicatori;
            const selectedOpt = scenarioSelect.options[scenarioSelect.selectedIndex];
            const scenLabel = selectedOpt ? (selectedOpt.dataset.label || selectedOpt.textContent) : 'scenariu';
            const kmStr = Number(ind.lungime_strazi_km || 0).toLocaleString('ro-RO', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
            const capInit = ind.trafic_mediu_initial !== null && ind.trafic_mediu_initial !== undefined
                ? Number(ind.trafic_mediu_initial).toLocaleString('ro-RO')
                : 'N/A';
            const capSim = ind.trafic_mediu_simulat !== null && ind.trafic_mediu_simulat !== undefined
                ? Number(ind.trafic_mediu_simulat).toLocaleString('ro-RO')
                : 'N/A';

            const segLabel = ind.nr_segmente_strazi_selectate === 1 ? '1 segment' : `${ind.nr_segmente_strazi_selectate} segmente`;
            scenarioSummaryEl.textContent =
                `Scenariu: ${scenLabel} pentru ${segLabel} (${kmStr} km, capacitate medie ${capInit} vehicule/h). ` +
                `Pe o rază de ${payload.buffer_m} m sunt afectate ${Number(ind.nr_cladiri_afectate).toLocaleString('ro-RO')} ` +
                `de clădiri cu aproximativ ${Number(ind.nr_locuitori_afectati).toLocaleString('ro-RO')} de locuitori.`;

            kpiResidentsEl.textContent = Number(ind.nr_locuitori_afectati || 0).toLocaleString('ro-RO');
            kpiBuildingsEl.textContent = Number(ind.nr_cladiri_afectate || 0).toLocaleString('ro-RO');
            kpiTrafficChangeEl.textContent = capInit !== 'N/A' ? `${capInit} → ${capSim}` : 'N/A';

            if (ind.variatie_trafic !== null && ind.variatie_trafic !== undefined && ind.variatie_trafic > 0) {
                kpiTrafficDeltaEl.textContent = `+${Number(ind.variatie_trafic).toLocaleString('ro-RO')}`;
                kpiTrafficDeltaLabelEl.textContent = 'vehicule/h în plus';
            } else if (ind.trafic_de_redistribuit !== null && ind.trafic_de_redistribuit !== undefined) {
                kpiTrafficDeltaEl.textContent = Number(ind.trafic_de_redistribuit).toLocaleString('ro-RO');
                kpiTrafficDeltaLabelEl.textContent = 'vehicule/h de redistribuit';
            } else {
                kpiTrafficDeltaEl.textContent = 'N/A';
                kpiTrafficDeltaLabelEl.textContent = 'vehicule/h de redistribuit';
            }

            // Tabel benzi de distanță
            bandsTbody.innerHTML = '';
            (data.benzi_distanta || []).forEach((b) => {
                const swatchColor = (BAND_COLORS[b.banda] || BAND_COLORS[2]).swatch;
                const tr = document.createElement('tr');
                tr.innerHTML = `
                    <td><span class="band-swatch" style="background:${swatchColor};"></span>${b.eticheta}</td>
                    <td class="num">${Number(b.cladiri || 0).toLocaleString('ro-RO')}</td>
                    <td class="num">${Number(b.locuitori || 0).toLocaleString('ro-RO')}</td>
                `;
                bandsTbody.appendChild(tr);
            });

            methodologyNoteEl.textContent =
                `Locuitorii sunt estimați sintetic pe clădire (${payload.mod_locuitori === 'proportional' ? 'ponderat cu aria din zonă' : 'integral pe clădirea atinsă'}), ` +
                `iar capacitatea e o valoare pe clasă de drum. Calculat în ${data.timp_executie_ms} ms (${data.scenariu.crs_calcul}).`;

            resultsSection.classList.remove('hidden');

            // Încadrare automată pe extinderea bufferului
            const bufExtent = bufferSource.getExtent();
            if (!ol.extent.isEmpty(bufExtent)) {
                map.getView().fit(bufExtent, {
                    padding: [60, 385, 60, 60],
                    maxZoom: 17,
                    duration: 600
                });
            }
        } catch (err) {
            showError(err.message || `Nu s-a putut contacta API-ul Plumber (${API_DISPLAY_URL}).`);
        } finally {
            runSimBtn.disabled = false;
            runSimBtn.textContent = 'Rulează simularea';
        }
    }

    function reseteazaSimulare() {
        clearError();
        bufferSource.clear();
        affectedBuildingsSource.clear();
        selectedRoadsSource.clear();
        drawSource.clear();
        drawnCoordsWgs84 = null;
        resultsSection.classList.add('hidden');
        streetInput.value = '';
        bufferSlider.value = 100;
        bufferValueEl.textContent = '100 m';
        scenarioSelect.value = '0';
        residentsModeSelect.value = 'proportional';
        drawStatusText.textContent = 'Dă clic pe hartă pentru a trasa coridorul (dublu-clic pentru a finaliza linia).';

        const extent = buildingsLayer.getSource().getExtent();
        if (!ol.extent.isEmpty(extent)) {
            map.getView().fit(extent, { padding: [50, 380, 50, 50], maxZoom: 17, duration: 600 });
        }
    }

    // Evenimente UI
    bufferSlider.addEventListener('input', () => {
        bufferValueEl.textContent = `${bufferSlider.value} m`;
    });

    streetInput.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') {
            e.preventDefault();
            ruleazaSimulare();
        }
    });

    togglePanelBtn.addEventListener('click', () => {
        const collapsed = whatifBody.classList.toggle('hidden');
        togglePanelBtn.textContent = collapsed ? '+' : '−';
    });

    runSimBtn.addEventListener('click', ruleazaSimulare);
    resetSimBtn.addEventListener('click', reseteazaSimulare);

    initApiConnection();
});
