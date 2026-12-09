// =====================================================================
// SBDG - Ocorrências Urbanas — interface web (Leaflet)
// =====================================================================

const STATUS_ROTULO = { aberta: 'Aberta', em_andamento: 'Em andamento', resolvida: 'Resolvida' };
const CORES_DENSIDADE = ['#ffffcc', '#fed976', '#fd8d3c', '#e31a1c', '#800026'];

const INDICADORES = {
  taxa_mil_hab: { titulo: 'Ocorrências por mil habitantes', casas: 1 },
  densidade_km2: { titulo: 'Ocorrências por km²', casas: 1 },
  populacao: { titulo: 'População (Censo 2022)', casas: 0 },
};

const estado = { categorias: [], modo: null, quebras: [], marcadorNovo: null, indicador: 'taxa_mil_hab' };

// ---------------------------------------------------------------------
// Mapa e camadas
// ---------------------------------------------------------------------
const mapa = L.map('mapa', { zoomControl: true }).setView([-19.825, -43.170], 13);

const osm = L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png', {
  maxZoom: 19, attribution: '&copy; OpenStreetMap',
}).addTo(mapa);
const satelite = L.tileLayer(
  'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
  { maxZoom: 19, attribution: 'Imagens &copy; Esri' });

const camadaBairros = L.geoJSON(null, { style: estiloBairro, onEachFeature: popupBairro }).addTo(mapa);
const camadaOcorrencias = L.geoJSON(null, {
  pointToLayer: (f, ll) => L.circleMarker(ll, estiloPonto(f)),
  onEachFeature: (f, layer) => layer.bindPopup(() => popupOcorrencia(f.properties), { minWidth: 240 }),
}).addTo(mapa);
const camadaSetores = L.geoJSON(null, {
  style: { color: '#3b3b98', weight: 1, fillOpacity: 0, dashArray: '3,3' },
  onEachFeature: (f, l) => l.bindTooltip(
    `Setor ${f.properties.cd_setor} (${f.properties.situacao})<br>` +
    `População: <b>${fmt(f.properties.populacao)}</b> · ${fmt(f.properties.domicilios)} domicílios<br>` +
    `${fmt(f.properties.hab_km2)} hab/km²`, { sticky: true }),
});
const camadaEquipamentos = L.geoJSON(null, {
  pointToLayer: (f, ll) => L.marker(ll, { icon: iconeEquipamento(f.properties.tipo) }),
  onEachFeature: (f, l) => l.bindTooltip(
    `<b>${esc(f.properties.nome)}</b><br>${f.properties.tipo === 'ensino' ? 'Ensino' : 'Saúde'}` +
    ` · ${esc(f.properties.bairro || '—')}`),
});
const camadaAnalise = L.featureGroup().addTo(mapa);
const camadaDesenho = L.featureGroup().addTo(mapa);

L.control.layers(
  { 'OpenStreetMap': osm, 'Satélite': satelite },
  { 'Bairros (indicador)': camadaBairros, 'Ocorrências': camadaOcorrencias,
    'Escolas e saúde (CNEFE)': camadaEquipamentos,
    'Setores censitários (IBGE)': camadaSetores,
    'Resultado das análises': camadaAnalise },
  { collapsed: false },
).addTo(mapa);
L.control.scale({ imperial: false }).addTo(mapa);

const controleDesenho = new L.Control.Draw({
  draw: { polygon: { allowIntersection: false, showArea: true }, polyline: false, rectangle: false,
          circle: false, marker: false, circlemarker: false },
  edit: { featureGroup: camadaDesenho, edit: false },
});
mapa.addControl(controleDesenho);

const legenda = L.control({ position: 'bottomright' });
legenda.onAdd = () => L.DomUtil.create('div', 'legenda');
legenda.addTo(mapa);

// ---------------------------------------------------------------------
// Estilos e popups
// ---------------------------------------------------------------------
function classeDensidade(v) {
  let i = 0;
  while (i < estado.quebras.length && v > estado.quebras[i]) i++;
  return Math.min(i, CORES_DENSIDADE.length - 1);
}

function estiloBairro(f) {
  return { color: '#444', weight: 1.2, fillOpacity: 0.45,
           fillColor: CORES_DENSIDADE[classeDensidade(f.properties[estado.indicador] || 0)] };
}

function iconeEquipamento(tipo) {
  const ensino = tipo === 'ensino';
  return L.divIcon({
    className: `equip ${ensino ? 'ensino' : 'saude'}`,
    html: ensino ? 'E' : '+', iconSize: [16, 16], iconAnchor: [8, 8],
  });
}

function estiloPonto(f) {
  const p = f.properties;
  return { radius: 6 + (p.prioridade - 1), color: '#222', weight: p.status === 'resolvida' ? 1 : 1.5,
           fillColor: p.cor, fillOpacity: p.status === 'resolvida' ? 0.35 : 0.9,
           dashArray: p.status === 'em_andamento' ? '2,2' : null };
}

function popupBairro(f, layer) {
  layer.bindTooltip(f.properties.nome, { sticky: true });
  layer.on('click', (e) => {
    if (estado.modo) return;  // em modo de clique o evento é tratado pelo mapa
    const p = f.properties;
    L.popup().setLatLng(e.latlng).setContent(`
      <div class="popup"><h4>${esc(p.nome)}</h4>
      <p>População: <b>${p.populacao != null ? fmt(p.populacao) : '—'}</b> hab. (Censo 2022)</p>
      <p>Área: <b>${p.area_km2.toLocaleString('pt-BR')} km²</b></p>
      <p>Ocorrências: <b>${p.total}</b> (${p.pendentes} pendentes)</p>
      <p>Por mil habitantes: <b>${p.taxa_mil_hab != null ? fmt(p.taxa_mil_hab) : '—'}</b></p>
      <p>Por km²: <b>${fmt(p.densidade_km2)}</b></p></div>`).openOn(mapa);
  });
}

function popupOcorrencia(p) {
  const opcoes = Object.entries(STATUS_ROTULO)
    .map(([v, r]) => `<option value="${v}" ${v === p.status ? 'selected' : ''}>${r}</option>`).join('');
  const div = L.DomUtil.create('div', 'popup');
  div.innerHTML = `
    <h4><span class="bola" style="background:${p.cor}"></span>${esc(p.titulo)}</h4>
    <p><b>${esc(p.categoria)}</b> — <span class="status ${p.status}">${STATUS_ROTULO[p.status]}</span></p>
    ${p.descricao ? `<p>${esc(p.descricao)}</p>` : ''}
    <p>Bairro: ${esc(p.bairro || '—')}</p>
    <p>Registro: ${p.data_registro}${p.data_resolucao ? `<br>Resolução: ${p.data_resolucao}` : ''}</p>
    ${p.distancia_m != null ? `<p>Distância: <b>${p.distancia_m.toLocaleString('pt-BR')} m</b></p>` : ''}
    <p style="color:#777">#${p.id} · ${p.lat.toFixed(5)}, ${p.lng.toFixed(5)}</p>
    <div class="acoes">
      <select>${opcoes}</select>
      <button data-a="prox">Próximas</button>
      <button data-a="del" title="Excluir">🗑</button>
    </div>`;
  div.querySelector('select').addEventListener('change', async (e) => {
    await api(`/api/ocorrencias/${p.id}`, { method: 'PATCH', body: { status: e.target.value } });
    mapa.closePopup();
    recarregar();
  });
  div.querySelector('[data-a=prox]').addEventListener('click', () => {
    mapa.closePopup();
    buscarProximas(L.latLng(p.lat, p.lng));
  });
  div.querySelector('[data-a=del]').addEventListener('click', async () => {
    if (!confirm(`Excluir a ocorrência #${p.id}?`)) return;
    await api(`/api/ocorrencias/${p.id}`, { method: 'DELETE' });
    mapa.closePopup();
    recarregar();
  });
  return div;
}

function atualizarLegenda() {
  const q = estado.quebras;
  const faixas = CORES_DENSIDADE.map((c, i) => {
    const de = i === 0 ? 0 : q[i - 1];
    const ate = q[i];
    if (i > 0 && de === undefined) return '';
    const c0 = INDICADORES[estado.indicador].casas;
    const txt = ate === undefined ? `&gt; ${fmt(de, c0)}` : `${fmt(de, c0)} – ${fmt(ate, c0)}`;
    return `<div><span class="q" style="background:${c}"></span>${txt}</div>`;
  }).join('');
  const cats = estado.categorias
    .map((c) => `<div><span class="bola" style="background:${c.cor}"></span>${esc(c.nome)}</div>`).join('');
  legenda.getContainer().innerHTML =
    `<b>${INDICADORES[estado.indicador].titulo}</b>${faixas}<hr style="margin:4px 0"><b>Categorias</b>${cats}
     <div style="margin-top:4px;color:#555">contorno tracejado = em andamento<br>transparente = resolvida</div>
     <hr style="margin:4px 0"><span class="equip ensino legenda-equip">E</span> Escola
     &nbsp;<span class="equip saude legenda-equip">+</span> Saúde`;
}

// ---------------------------------------------------------------------
// Comunicação com a API
// ---------------------------------------------------------------------
async function api(url, { method = 'GET', body, form } = {}) {
  const opts = { method, headers: {} };
  if (body) { opts.body = JSON.stringify(body); opts.headers['Content-Type'] = 'application/json'; }
  if (form) opts.body = form;
  const r = await fetch(url, opts);
  if (!r.ok) {
    let msg = r.statusText;
    try { const j = await r.json(); msg = typeof j.detail === 'string' ? j.detail : JSON.stringify(j.detail); } catch (_) {}
    alert(`Erro: ${msg}`);
    throw new Error(msg);
  }
  return r.status === 204 ? null : r.json();
}

function filtrosQS(extra = {}) {
  const qs = new URLSearchParams();
  document.querySelectorAll('#f-categorias input:checked').forEach((i) => qs.append('categoria_id', i.value));
  document.querySelectorAll('input[name=f-status]:checked').forEach((i) => qs.append('status', i.value));
  const b = val('f-bairro'); if (b) qs.set('bairro_id', b);
  const ini = val('f-inicio'); if (ini) qs.set('inicio', ini);
  const fim = val('f-fim'); if (fim) qs.set('fim', fim);
  // se nenhuma categoria/status estiver marcada, envia categoria inexistente (resultado vazio)
  if (!qs.has('categoria_id')) qs.append('categoria_id', '-1');
  if (!qs.has('status')) qs.append('categoria_id', '-1');
  Object.entries(extra).forEach(([k, v]) => qs.set(k, v));
  return qs.toString();
}

// ---------------------------------------------------------------------
// Carregamento principal
// ---------------------------------------------------------------------
async function iniciar() {
  estado.categorias = await api('/api/categorias');
  document.getElementById('f-categorias').innerHTML = estado.categorias.map((c) =>
    `<label><input type="checkbox" value="${c.id}" checked><span class="bola" style="background:${c.cor}"></span>${esc(c.nome)}</label>`).join('');
  document.getElementById('n-categoria').innerHTML = estado.categorias
    .map((c) => `<option value="${c.id}">${esc(c.nome)}</option>`).join('');
  await recarregar(true);
  const [setores, equipamentos] = await Promise.all([api('/api/setores'), api('/api/equipamentos')]);
  camadaSetores.addData(setores);
  camadaEquipamentos.addData(equipamentos);
}

function reclassificarBairros() {
  const dens = estado.bairros.features.map((f) => f.properties[estado.indicador] || 0).sort((a, b) => a - b);
  estado.quebras = [...new Set([0.2, 0.4, 0.6, 0.8].map((p) => dens[Math.floor(p * (dens.length - 1))]))];
  camadaBairros.setStyle(estiloBairro);
  atualizarLegenda();
}
document.getElementById('indicador').addEventListener('change', (e) => {
  estado.indicador = e.target.value;
  reclassificarBairros();
});

async function recarregar(ajustarZoom = false) {
  const qs = filtrosQS();
  const [bairros, ocorr] = await Promise.all([api(`/api/bairros?${qs}`), api(`/api/ocorrencias?${qs}`)]);

  // quebras por quantis da densidade (classificação do mapa coroplético)
  estado.bairros = bairros;
  const dens = bairros.features.map((f) => f.properties[estado.indicador] || 0).sort((a, b) => a - b);
  estado.quebras = [...new Set([0.2, 0.4, 0.6, 0.8].map((p) => dens[Math.floor(p * (dens.length - 1))]))];

  camadaBairros.clearLayers().addData(bairros);
  camadaOcorrencias.clearLayers().addData(ocorr);
  camadaBairros.bringToBack();
  atualizarLegenda();

  const sel = document.getElementById('f-bairro');
  const atual = sel.value;
  sel.innerHTML = '<option value="">Todos</option>' + bairros.features
    .map((f) => `<option value="${f.properties.id}">${esc(f.properties.nome)}</option>`).join('');
  sel.value = atual;

  document.getElementById('contagem').textContent = `${ocorr.features.length} ocorrência(s) encontrada(s).`;
  const lista = document.getElementById('lista');
  lista.innerHTML = ocorr.features.slice(0, 200).map((f) => {
    const p = f.properties;
    return `<li data-id="${p.id}"><span class="bola" style="background:${p.cor}"></span>${esc(p.titulo)}
      <span class="status ${p.status}">${STATUS_ROTULO[p.status]}</span>
      <small>${esc(p.bairro || 'Fora dos bairros')} · ${p.data_registro}</small></li>`;
  }).join('');
  lista.querySelectorAll('li').forEach((li) => li.addEventListener('click', () => abrirOcorrencia(+li.dataset.id)));

  if (ajustarZoom && bairros.features.length) mapa.fitBounds(camadaBairros.getBounds());
  if (document.getElementById('aba-stats').classList.contains('ativa')) carregarEstatisticas();
}

function abrirOcorrencia(id) {
  camadaOcorrencias.eachLayer((l) => {
    if (l.feature.properties.id === id) { mapa.setView(l.getLatLng(), 17); l.openPopup(); }
  });
}

// ---------------------------------------------------------------------
// Abas e modos de clique no mapa
// ---------------------------------------------------------------------
document.querySelectorAll('.abas button').forEach((b) => b.addEventListener('click', () => {
  document.querySelectorAll('.abas button, .aba').forEach((e) => e.classList.remove('ativa'));
  b.classList.add('ativa');
  document.getElementById(`aba-${b.dataset.aba}`).classList.add('ativa');
  definirModo(b.dataset.aba === 'nova' ? 'nova' : null);
  if (b.dataset.aba === 'stats') carregarEstatisticas();
}));

function definirModo(modo) {
  estado.modo = modo;
  mapa.getContainer().classList.toggle('modo-clique', !!modo);
  document.getElementById('btn-proximas').classList.toggle('ativo', modo === 'proximas');
  if (modo !== 'nova' && estado.marcadorNovo) { mapa.removeLayer(estado.marcadorNovo); estado.marcadorNovo = null; }
}

function cliqueNoMapa(e) {
  if (estado.modo === 'nova') {
    document.getElementById('n-lat').value = e.latlng.lat.toFixed(6);
    document.getElementById('n-lng').value = e.latlng.lng.toFixed(6);
    if (estado.marcadorNovo) estado.marcadorNovo.setLatLng(e.latlng);
    else estado.marcadorNovo = L.marker(e.latlng, { draggable: true }).addTo(mapa)
      .on('dragend', (ev) => cliqueNoMapa({ latlng: ev.target.getLatLng() }));
  } else if (estado.modo === 'proximas') {
    definirModo(null);
    buscarProximas(e.latlng);
  }
}
mapa.on('click', cliqueNoMapa);
// o popup de uma ocorrência interrompe a propagação do clique até o mapa;
// em modo de escolha de ponto, o clique sobre um marcador também vale
camadaOcorrencias.on('click', (e) => {
  if (!estado.modo) return;
  setTimeout(() => mapa.closePopup());
  cliqueNoMapa(e);
});

// ---------------------------------------------------------------------
// Filtros
// ---------------------------------------------------------------------
document.getElementById('btn-aplicar').addEventListener('click', () => recarregar());
document.getElementById('btn-limpar').addEventListener('click', () => {
  document.querySelectorAll('#aba-filtros input[type=checkbox]').forEach((i) => { i.checked = true; });
  ['f-bairro', 'f-inicio', 'f-fim'].forEach((id) => { document.getElementById(id).value = ''; });
  recarregar();
});

// ---------------------------------------------------------------------
// Nova ocorrência
// ---------------------------------------------------------------------
document.getElementById('form-nova').addEventListener('submit', async (e) => {
  e.preventDefault();
  const msg = document.getElementById('nova-msg');
  if (!val('n-lat')) { msg.className = 'info erro'; msg.textContent = 'Clique no mapa para escolher o local.'; return; }
  const o = await api('/api/ocorrencias', { method: 'POST', body: {
    titulo: val('n-titulo'), descricao: val('n-descricao') || null,
    categoria_id: +val('n-categoria'), lat: +val('n-lat'), lng: +val('n-lng') } });
  msg.className = 'info ok';
  msg.textContent = `Ocorrência #${o.id} registrada${o.bairro ? ` no bairro ${o.bairro}` : ' (fora dos bairros cadastrados)'}.`;
  e.target.reset();
  if (estado.marcadorNovo) { mapa.removeLayer(estado.marcadorNovo); estado.marcadorNovo = null; }
  await recarregar();
});

// ---------------------------------------------------------------------
// Análises espaciais
// ---------------------------------------------------------------------
const resultado = document.getElementById('resultado-analise');

document.getElementById('btn-proximas').addEventListener('click', () =>
  definirModo(estado.modo === 'proximas' ? null : 'proximas'));

async function buscarProximas(latlng) {
  const raio = +val('a-raio') || 400;
  const fc = await api(`/api/analise/proximas?${filtrosQS({ lat: latlng.lat, lng: latlng.lng, raio_m: raio })}`);
  camadaAnalise.clearLayers();
  L.circle(latlng, { radius: raio, color: '#1f4e79', weight: 2, fillOpacity: 0.08 }).addTo(camadaAnalise);
  L.circleMarker(latlng, { radius: 5, color: '#1f4e79', fillOpacity: 1 }).addTo(camadaAnalise);
  fc.features.forEach((f) => {
    const [lng, lat] = f.geometry.coordinates;
    L.polyline([latlng, [lat, lng]], { color: '#1f4e79', weight: 1, opacity: 0.5 }).addTo(camadaAnalise);
  });
  mapa.fitBounds(camadaAnalise.getBounds(), { padding: [30, 30] });
  mostrarAba('analises');
  resultado.innerHTML = `<h3>Raio de ${raio} m</h3>
    <p>Ponto no bairro: <b>${esc(fc.bairro_do_ponto || '—')}</b><br>${fc.features.length} ocorrência(s) no raio.</p>
    <table><tr><th>Dist. (m)</th><th>Ocorrência</th><th>Status</th></tr>${fc.features.map((f) => {
      const p = f.properties;
      return `<tr data-id="${p.id}" style="cursor:pointer"><td>${p.distancia_m}</td>
        <td><span class="bola" style="background:${p.cor}"></span>${esc(p.titulo)}</td>
        <td><span class="status ${p.status}">${STATUS_ROTULO[p.status]}</span></td></tr>`;
    }).join('')}</table>`;
  resultado.querySelectorAll('tr[data-id]').forEach((tr) =>
    tr.addEventListener('click', () => abrirOcorrencia(+tr.dataset.id)));
}

mapa.on(L.Draw.Event.CREATED, async (e) => {
  camadaDesenho.clearLayers();
  camadaAnalise.clearLayers();
  camadaDesenho.addLayer(e.layer);
  const fc = await api(`/api/analise/area?${filtrosQS()}`, { method: 'POST', body: { geometry: e.layer.toGeoJSON().geometry } });
  const max = Math.max(1, ...fc.resumo.map((r) => r.total));
  mostrarAba('analises');
  resultado.innerHTML = `<h3>Área desenhada</h3>
    <p>Área: <b>${(fc.area_km2 || 0).toLocaleString('pt-BR')} km²</b><br>
    Bairros atingidos: ${esc(fc.bairros || '—')}<br>
    <b>${fc.features.length}</b> ocorrência(s) dentro da área.</p>
    <table>${fc.resumo.map((r) => `<tr><td><span class="bola" style="background:${r.cor}"></span>${esc(r.categoria)}</td>
      <td style="width:40%"><div class="barra" style="width:${100 * r.total / max}%;background:${r.cor}"></div></td>
      <td>${r.total}</td></tr>`).join('')}</table>`;
});

document.getElementById('btn-hex').addEventListener('click', async () => {
  const fc = await api(`/api/analise/hexagonos?${filtrosQS({ tamanho_m: +val('a-hex') || 250 })}`);
  camadaAnalise.clearLayers();
  const max = Math.max(1, ...fc.features.map((f) => f.properties.total));
  L.geoJSON(fc, {
    style: (f) => {
      const t = f.properties.total / max;
      return { color: '#5a0000', weight: 0.6, fillColor: CORES_DENSIDADE[Math.min(4, Math.floor(t * 5))], fillOpacity: 0.75 };
    },
    onEachFeature: (f, l) => l.bindTooltip(`${f.properties.total} ocorrência(s)`),
  }).addTo(camadaAnalise);
  resultado.innerHTML = `<h3>Grade hexagonal</h3><p>${fc.features.length} hexágonos com ocorrências; máximo de
    <b>${max}</b> ocorrência(s) num hexágono.</p>
    <p class="dica">Dica: desligue a camada “Bairros” para visualizar melhor.</p>`;
});

document.getElementById('btn-clusters').addEventListener('click', async () => {
  const fc = await api(`/api/analise/clusters?${filtrosQS({ eps_m: +val('a-eps') || 150, min_pontos: +val('a-min') || 6 })}`);
  camadaAnalise.clearLayers();
  L.geoJSON(fc, {
    style: (f) => ({ color: '#111', weight: 3, fillColor: f.properties.cor, fillOpacity: 0.25, dashArray: '8,5' }),
    onEachFeature: (f, l) => l.bindTooltip(
      `Foco ${f.properties.cluster + 1}: ${f.properties.total} ocorrências<br>Predomínio: ${esc(f.properties.categoria_predominante)}`),
  }).addTo(camadaAnalise);
  if (fc.features.length) mapa.fitBounds(camadaAnalise.getBounds(), { padding: [40, 40] });
  resultado.innerHTML = `<h3>Focos detectados (DBSCAN)</h3>
    <p>${fc.features.length} foco(s) encontrado(s).</p>
    <table><tr><th>#</th><th>Qtd.</th><th>Predomínio</th><th>Bairro</th></tr>${fc.features.map((f) => {
      const p = f.properties;
      return `<tr><td>${p.cluster + 1}</td><td>${p.total}</td>
        <td><span class="bola" style="background:${p.cor}"></span>${esc(p.categoria_predominante)}</td>
        <td>${esc(p.bairro || '—')}</td></tr>`;
    }).join('')}</table>`;
});

document.getElementById('btn-equipamentos').addEventListener('click', async () => {
  const raio = +val('a-eq-raio') || 200;
  const extra = { raio_m: raio, prioridade_min: val('a-eq-prio') || 3 };
  if (val('a-eq-tipo')) extra.tipo = val('a-eq-tipo');
  const fc = await api(`/api/analise/equipamentos?${filtrosQS(extra)}`);
  camadaAnalise.clearLayers();
  fc.features.forEach((f) => {
    const [lng, lat] = f.geometry.coordinates;
    const p = f.properties;
    L.circle([lat, lng], { radius: raio, color: p.tipo === 'ensino' ? '#1f4e79' : '#b00020',
                           weight: 2, fillOpacity: 0.07 }).addTo(camadaAnalise);
    L.marker([lat, lng], { icon: iconeEquipamento(p.tipo) })
      .bindTooltip(`<b>${esc(p.nome)}</b><br>${p.total} ocorrência(s) a até ${raio} m`).addTo(camadaAnalise);
    p.ocorrencias.forEach((o) => L.polyline([[lat, lng], [o.lat, o.lng]],
      { color: o.cor, weight: 2, opacity: 0.8 }).addTo(camadaAnalise));
  });
  if (fc.features.length) mapa.fitBounds(camadaAnalise.getBounds(), { padding: [30, 30] });
  resultado.innerHTML = `<h3>Escolas e saúde com ocorrências a até ${raio} m</h3>
    <p>${fc.features.length} estabelecimento(s) afetado(s).</p>
    <table><tr><th>Estabelecimento</th><th>Qtd.</th><th>Mais próxima</th></tr>${fc.features.map((f) => {
      const p = f.properties; const o = p.ocorrencias[0];
      return `<tr data-id="${o.id}" style="cursor:pointer">
        <td><span class="equip ${p.tipo} legenda-equip">${p.tipo === 'ensino' ? 'E' : '+'}</span>${esc(p.nome)}
          <small style="display:block;color:#666">${esc(p.bairro || '—')}</small></td>
        <td>${p.total}</td>
        <td><span class="bola" style="background:${o.cor}"></span>${o.distancia_m} m</td></tr>`;
    }).join('')}</table>`;
  resultado.querySelectorAll('tr[data-id]').forEach((tr) =>
    tr.addEventListener('click', () => abrirOcorrencia(+tr.dataset.id)));
});

document.getElementById('btn-limpar-analise').addEventListener('click', () => {
  camadaAnalise.clearLayers(); camadaDesenho.clearLayers(); resultado.innerHTML = '';
});

// ---------------------------------------------------------------------
// Estatísticas
// ---------------------------------------------------------------------
async function carregarEstatisticas() {
  const s = await api(`/api/analise/estatisticas?${filtrosQS()}`);
  const barras = (linhas, rot, cor) => {
    const max = Math.max(1, ...linhas.map((l) => l.total));
    return `<table>${linhas.map((l) => `<tr><td>${rot(l)}</td>
      <td style="width:45%"><div class="barra" style="width:${100 * l.total / max}%;background:${cor(l)}"></div></td>
      <td>${l.total}</td></tr>`).join('')}</table>`;
  };
  const corStatus = { aberta: '#c0392b', em_andamento: '#d68910', resolvida: '#1e8449' };
  document.getElementById('stats').innerHTML = `
    <div class="kpis">
      <div class="kpi"><b>${s.geral.total}</b>ocorrências</div>
      <div class="kpi"><b>${s.geral.dias_medios_resolucao ?? '—'}</b>dias p/ resolver (média)</div>
    </div>
    <h3>Por status</h3>${barras(s.por_status, (l) => STATUS_ROTULO[l.status], (l) => corStatus[l.status])}
    <h3>Por categoria</h3>${barras(s.por_categoria, (l) => `<span class="bola" style="background:${l.cor}"></span>${esc(l.nome)}`, (l) => l.cor)}
    <h3>Por mês de registro</h3>${barras(s.por_mes, (l) => l.mes, () => '#1f4e79')}`;
}

// ---------------------------------------------------------------------
// Importação de bairros
// ---------------------------------------------------------------------
document.getElementById('form-importar').addEventListener('submit', async (e) => {
  e.preventDefault();
  const form = new FormData();
  form.append('arquivo', document.getElementById('i-arquivo').files[0]);
  const qs = new URLSearchParams({ campo_nome: val('i-campo') || 'nome',
    substituir: document.getElementById('i-substituir').checked });
  const r = await api(`/api/bairros/importar?${qs}`, { method: 'POST', form });
  const msg = document.getElementById('importar-msg');
  msg.className = 'info ok';
  msg.textContent = `${r.importados} bairro(s) importado(s), ${r.ignorados} feição(ões) ignorada(s); ` +
    `${r.ocorrencias_reatribuidas} ocorrência(s) reassociada(s).`;
  await recarregar(true);
});

// ---------------------------------------------------------------------
// Utilitários
// ---------------------------------------------------------------------
function val(id) { return document.getElementById(id).value.trim(); }
function fmt(n, casas = 1) { return Number(n).toLocaleString('pt-BR', { maximumFractionDigits: casas }); }
function esc(s) { return String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]); }
function mostrarAba(nome) { document.querySelector(`.abas button[data-aba=${nome}]`).click(); }

iniciar();
