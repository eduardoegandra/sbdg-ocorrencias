"""
SBDG - Ocorrências Urbanas
Backend (FastAPI) que expõe o banco PostGIS para a interface web com mapa.

Todas as operações espaciais são feitas no banco (PostGIS); a aplicação
apenas monta as consultas SQL e devolve GeoJSON para o Leaflet.
"""

import json
import os
from datetime import date
from pathlib import Path
from typing import Any, Optional

from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, File, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, Field

DATABASE_URL = os.getenv(
    "DATABASE_URL", "postgresql://sbdg:sbdg@localhost:5433/ocorrencias"
)
SRID_METRICO = 31983  # SIRGAS 2000 / UTM 23S
STATUS_VALIDOS = {"aberta", "em_andamento", "resolvida"}

pool = ConnectionPool(DATABASE_URL, min_size=1, max_size=10, open=False,
                      kwargs={"row_factory": dict_row})


@asynccontextmanager
async def lifespan(_app: FastAPI):
    pool.open(wait=True)
    yield
    pool.close()


app = FastAPI(title="SBDG - Ocorrências Urbanas", lifespan=lifespan)


# ---------------------------------------------------------------------------
# Utilitários
# ---------------------------------------------------------------------------
def consultar(sql: str, params: Any = None) -> list[dict]:
    with pool.connection() as conn:
        return conn.execute(sql, params).fetchall()


def consultar_um(sql: str, params: Any = None) -> Optional[dict]:
    with pool.connection() as conn:
        return conn.execute(sql, params).fetchone()


def feature_collection(rows: list[dict]) -> dict:
    """Converte linhas com coluna 'geojson' (texto) em FeatureCollection."""
    feats = []
    for r in rows:
        r = dict(r)
        geom = json.loads(r.pop("geojson"))
        feats.append({"type": "Feature", "geometry": geom, "properties": r})
    return {"type": "FeatureCollection", "features": feats}


class Filtros:
    """Filtros comuns às consultas de ocorrências (alias da tabela: o)."""

    def __init__(self, categoria_id: Optional[list[int]], status: Optional[list[str]],
                 bairro_id: Optional[int], inicio: Optional[date], fim: Optional[date]):
        self.where: list[str] = []
        self.params: dict[str, Any] = {}
        if categoria_id:
            self.where.append("o.categoria_id = ANY(%(f_cat)s)")
            self.params["f_cat"] = categoria_id
        if status:
            invalidos = set(status) - STATUS_VALIDOS
            if invalidos:
                raise HTTPException(400, f"Status inválido: {', '.join(invalidos)}")
            self.where.append("o.status::text = ANY(%(f_status)s)")
            self.params["f_status"] = status
        if bairro_id:
            self.where.append("o.bairro_id = %(f_bairro)s")
            self.params["f_bairro"] = bairro_id
        if inicio:
            self.where.append("o.data_registro >= %(f_ini)s")
            self.params["f_ini"] = inicio
        if fim:
            self.where.append("o.data_registro < %(f_fim)s::date + 1")
            self.params["f_fim"] = fim

    def sql(self, extra: Optional[list[str]] = None) -> str:
        conds = self.where + (extra or [])
        return ("WHERE " + " AND ".join(conds)) if conds else ""

    def join_cond(self) -> str:
        """Mesmas condições, para usar dentro de um LEFT JOIN ... ON."""
        return "".join(f" AND {c}" for c in self.where)


def filtros_dep(
    categoria_id: Optional[list[int]] = Query(None),
    status: Optional[list[str]] = Query(None),
    bairro_id: Optional[int] = None,
    inicio: Optional[date] = None,
    fim: Optional[date] = None,
) -> Filtros:
    return Filtros(categoria_id, status, bairro_id, inicio, fim)


SELECT_OCORRENCIA = """
    SELECT o.id, o.titulo, o.descricao, o.status::text AS status,
           to_char(o.data_registro, 'YYYY-MM-DD HH24:MI') AS data_registro,
           to_char(o.data_resolucao, 'YYYY-MM-DD HH24:MI') AS data_resolucao,
           o.categoria_id, c.nome AS categoria, c.cor, c.prioridade,
           o.bairro_id, b.nome AS bairro,
           ST_Y(o.geom) AS lat, ST_X(o.geom) AS lng,
           ST_AsGeoJSON(o.geom, 6) AS geojson
      FROM ocorrencia o
      JOIN categoria c ON c.id = o.categoria_id
      LEFT JOIN bairro b ON b.id = o.bairro_id
"""


# ---------------------------------------------------------------------------
# Categorias e bairros
# ---------------------------------------------------------------------------
@app.get("/api/categorias")
def listar_categorias():
    return consultar("SELECT id, nome, cor, prioridade FROM categoria ORDER BY nome")


@app.get("/api/bairros")
def listar_bairros(f: Filtros = Depends(filtros_dep)):
    """Bairros com indicadores (respeitando os filtros) para o mapa coroplético."""
    # o filtro de bairro não se aplica aqui (todos os bairros são exibidos)
    f.where = [w for w in f.where if "f_bairro" not in w]
    sql = f"""
        SELECT b.id, b.nome, b.populacao,
               ROUND((ST_Area(b.geom::geography) / 1e6)::numeric, 3)::float AS area_km2,
               COUNT(o.id) AS total,
               COUNT(o.id) FILTER (WHERE o.status <> 'resolvida') AS pendentes,
               ROUND((COUNT(o.id) / NULLIF(ST_Area(b.geom::geography) / 1e6, 0))::numeric, 2)::float
                   AS densidade_km2,
               ROUND((COUNT(o.id) * 1000.0 / NULLIF(b.populacao, 0))::numeric, 2)::float
                   AS taxa_mil_hab,
               ST_AsGeoJSON(b.geom, 6) AS geojson
          FROM bairro b
          LEFT JOIN ocorrencia o ON o.bairro_id = b.id {f.join_cond()}
         GROUP BY b.id
         ORDER BY b.nome
    """
    return feature_collection(consultar(sql, f.params))


@app.post("/api/bairros/importar")
async def importar_bairros(arquivo: UploadFile = File(...), campo_nome: str = "nome",
                           substituir: bool = False):
    """Importa limites de bairros de um arquivo GeoJSON (Polygon/MultiPolygon).

    Bairros com o mesmo nome são atualizados. Depois da importação todas as
    ocorrências são reassociadas ao bairro que as contém e a população dos
    bairros importados é estimada por interpolação areal dos setores censitários.
    """
    try:
        dados = json.loads(await arquivo.read())
    except Exception:
        raise HTTPException(400, "Arquivo não é um GeoJSON válido.")
    feats = dados.get("features") if dados.get("type") == "FeatureCollection" else [dados]
    if not feats:
        raise HTTPException(400, "Nenhuma feição encontrada.")

    importados, ignorados = 0, 0
    with pool.connection() as conn, conn.transaction():
        if substituir:
            conn.execute("UPDATE ocorrencia SET bairro_id = NULL")
            conn.execute("DELETE FROM bairro")
        for i, ft in enumerate(feats):
            geom = ft.get("geometry")
            props = ft.get("properties") or {}
            if not geom or geom.get("type") not in ("Polygon", "MultiPolygon"):
                ignorados += 1
                continue
            nome = str(props.get(campo_nome) or f"Bairro {i + 1}")[:100]
            conn.execute(
                """
                INSERT INTO bairro (nome, geom)
                VALUES (%s, ST_Multi(ST_CollectionExtract(
                            ST_MakeValid(ST_SetSRID(ST_GeomFromGeoJSON(%s), 4326)), 3)))
                ON CONFLICT (nome) DO UPDATE SET geom = EXCLUDED.geom, populacao = NULL
                """,
                (nome, json.dumps(geom)),
            )
            importados += 1
        reatribuidas = conn.execute("SELECT fn_reatribuir_bairros() AS n").fetchone()["n"]
        conn.execute("SELECT fn_estimar_populacao_bairros()")
    return {"importados": importados, "ignorados": ignorados,
            "ocorrencias_reatribuidas": reatribuidas}


# ---------------------------------------------------------------------------
# Setores censitários e equipamentos (dados do IBGE)
# ---------------------------------------------------------------------------
@app.get("/api/setores")
def listar_setores():
    """Setores censitários do Censo 2022 com população e densidade demográfica."""
    return feature_collection(consultar("""
        SELECT s.cd_setor, s.situacao, s.populacao, s.domicilios,
               ROUND((ST_Area(s.geom::geography) / 1e6)::numeric, 3)::float AS area_km2,
               ROUND((s.populacao / NULLIF(ST_Area(s.geom::geography) / 1e6, 0))::numeric)::int
                   AS hab_km2,
               ST_AsGeoJSON(s.geom, 6) AS geojson
          FROM setor_censitario s
         ORDER BY s.cd_setor
    """))


@app.get("/api/equipamentos")
def listar_equipamentos(tipo: Optional[str] = Query(None, pattern="^(ensino|saude)$")):
    """Escolas e unidades de saúde (CNEFE/IBGE), com o bairro em que estão."""
    return feature_collection(consultar("""
        SELECT e.id, e.tipo, e.nome, b.nome AS bairro,
               ST_AsGeoJSON(e.geom, 6) AS geojson
          FROM equipamento e
          LEFT JOIN bairro b ON ST_Contains(b.geom, e.geom)
         WHERE %(tipo)s::text IS NULL OR e.tipo = %(tipo)s
         ORDER BY e.tipo, e.nome
    """, {"tipo": tipo}))


# ---------------------------------------------------------------------------
# CRUD de ocorrências
# ---------------------------------------------------------------------------
class OcorrenciaIn(BaseModel):
    titulo: str = Field(..., min_length=3, max_length=120)
    descricao: Optional[str] = None
    categoria_id: int
    lat: float = Field(..., ge=-90, le=90)
    lng: float = Field(..., ge=-180, le=180)


class OcorrenciaPatch(BaseModel):
    titulo: Optional[str] = Field(None, min_length=3, max_length=120)
    descricao: Optional[str] = None
    categoria_id: Optional[int] = None
    status: Optional[str] = None
    lat: Optional[float] = Field(None, ge=-90, le=90)
    lng: Optional[float] = Field(None, ge=-180, le=180)


def obter_ocorrencia(oid: int) -> dict:
    row = consultar_um(SELECT_OCORRENCIA + " WHERE o.id = %s", (oid,))
    if not row:
        raise HTTPException(404, "Ocorrência não encontrada.")
    row = dict(row)
    row["geometry"] = json.loads(row.pop("geojson"))
    return row


@app.get("/api/ocorrencias")
def listar_ocorrencias(f: Filtros = Depends(filtros_dep)):
    sql = SELECT_OCORRENCIA + f.sql() + " ORDER BY o.data_registro DESC"
    return feature_collection(consultar(sql, f.params))


@app.get("/api/ocorrencias/{oid}")
def detalhar_ocorrencia(oid: int):
    return obter_ocorrencia(oid)


@app.post("/api/ocorrencias", status_code=201)
def criar_ocorrencia(o: OcorrenciaIn):
    row = consultar_um(
        """
        INSERT INTO ocorrencia (titulo, descricao, categoria_id, geom)
        VALUES (%s, %s, %s, ST_SetSRID(ST_MakePoint(%s, %s), 4326))
        RETURNING id
        """,
        (o.titulo, o.descricao, o.categoria_id, o.lng, o.lat),
    )
    return obter_ocorrencia(row["id"])


@app.patch("/api/ocorrencias/{oid}")
def atualizar_ocorrencia(oid: int, o: OcorrenciaPatch):
    sets, params = [], {"id": oid}
    for campo in ("titulo", "descricao", "categoria_id"):
        valor = getattr(o, campo)
        if valor is not None:
            sets.append(f"{campo} = %({campo})s")
            params[campo] = valor
    if o.status is not None:
        if o.status not in STATUS_VALIDOS:
            raise HTTPException(400, "Status inválido.")
        sets.append("status = %(status)s::status_ocorrencia")
        params["status"] = o.status
    if o.lat is not None and o.lng is not None:
        sets.append("geom = ST_SetSRID(ST_MakePoint(%(lng)s, %(lat)s), 4326)")
        params.update(lat=o.lat, lng=o.lng)
    if not sets:
        raise HTTPException(400, "Nada para atualizar.")
    row = consultar_um(f"UPDATE ocorrencia SET {', '.join(sets)} WHERE id = %(id)s RETURNING id",
                       params)
    if not row:
        raise HTTPException(404, "Ocorrência não encontrada.")
    return obter_ocorrencia(oid)


@app.delete("/api/ocorrencias/{oid}", status_code=204)
def excluir_ocorrencia(oid: int):
    row = consultar_um("DELETE FROM ocorrencia WHERE id = %s RETURNING id", (oid,))
    if not row:
        raise HTTPException(404, "Ocorrência não encontrada.")


# ---------------------------------------------------------------------------
# Análises espaciais
# ---------------------------------------------------------------------------
@app.get("/api/analise/proximas")
def ocorrencias_proximas(lat: float, lng: float, raio_m: float = Query(500, gt=0, le=10000),
                         f: Filtros = Depends(filtros_dep)):
    """Ocorrências dentro de um raio (ST_DWithin em geography), ordenadas por distância."""
    f.params.update(lat=lat, lng=lng, raio=raio_m)
    ponto = "ST_SetSRID(ST_MakePoint(%(lng)s, %(lat)s), 4326)"
    sql = SELECT_OCORRENCIA.replace(
        "SELECT o.id,",
        f"SELECT ROUND(ST_Distance(o.geom::geography, {ponto}::geography)::numeric, 1)::float"
        " AS distancia_m, o.id,",
    ) + f.sql([f"ST_DWithin(o.geom::geography, {ponto}::geography, %(raio)s)"]) \
      + f" ORDER BY o.geom <-> {ponto}"
    rows = consultar(sql, f.params)
    bairro = consultar_um(f"SELECT nome FROM bairro WHERE ST_Contains(geom, {ponto})",
                          {"lat": lat, "lng": lng})
    fc = feature_collection(rows)
    fc["bairro_do_ponto"] = bairro["nome"] if bairro else None
    return fc


class AreaIn(BaseModel):
    geometry: dict


@app.post("/api/analise/area")
def ocorrencias_na_area(area: AreaIn, f: Filtros = Depends(filtros_dep)):
    """Ocorrências dentro de um polígono desenhado pelo usuário (ST_Within)."""
    if area.geometry.get("type") not in ("Polygon", "MultiPolygon"):
        raise HTTPException(400, "A área deve ser um polígono.")
    f.params["area"] = json.dumps(area.geometry)
    poly = "ST_MakeValid(ST_SetSRID(ST_GeomFromGeoJSON(%(area)s), 4326))"
    rows = consultar(SELECT_OCORRENCIA + f.sql([f"ST_Within(o.geom, {poly})"]), f.params)
    resumo = consultar(
        f"""
        SELECT c.nome AS categoria, c.cor, COUNT(*) AS total
          FROM ocorrencia o JOIN categoria c ON c.id = o.categoria_id
          {f.sql([f"ST_Within(o.geom, {poly})"])}
         GROUP BY c.nome, c.cor ORDER BY total DESC
        """, f.params)
    info = consultar_um(
        f"""
        SELECT ROUND((ST_Area({poly}::geography) / 1e6)::numeric, 3)::float AS area_km2,
               string_agg(b.nome, ', ' ORDER BY b.nome) AS bairros
          FROM bairro b WHERE ST_Intersects(b.geom, {poly})
        """, {"area": f.params["area"]})
    fc = feature_collection(rows)
    fc.update(resumo=resumo, area_km2=info["area_km2"], bairros=info["bairros"])
    return fc


@app.get("/api/analise/hexagonos")
def grade_hexagonal(tamanho_m: float = Query(250, ge=50, le=2000),
                    f: Filtros = Depends(filtros_dep)):
    """Agrega ocorrências numa grade hexagonal (ST_HexagonGrid) em projeção métrica."""
    f.params["tam"] = tamanho_m
    sql = f"""
        WITH pts AS (
            SELECT ST_Transform(o.geom, {SRID_METRICO}) AS g
              FROM ocorrencia o {f.sql()}
        ),
        ext AS (SELECT ST_Extent(g) AS e FROM pts),
        hex AS (
            SELECT h.geom, h.i, h.j
              FROM ext, ST_HexagonGrid(%(tam)s, ST_SetSRID(ext.e::geometry, {SRID_METRICO})) h
        )
        SELECT COUNT(*) AS total,
               ST_AsGeoJSON(ST_Transform(hex.geom, 4326), 6) AS geojson
          FROM hex JOIN pts ON ST_Intersects(hex.geom, pts.g)
         GROUP BY hex.i, hex.j, hex.geom
    """
    return feature_collection(consultar(sql, f.params))


@app.get("/api/analise/clusters")
def agrupamentos(eps_m: float = Query(150, ge=10, le=2000),
                 min_pontos: int = Query(5, ge=2, le=100),
                 f: Filtros = Depends(filtros_dep)):
    """Detecta focos de ocorrências com DBSCAN (ST_ClusterDBSCAN)."""
    f.params.update(eps=eps_m, minp=min_pontos)
    sql = f"""
        WITH pts AS (
            SELECT o.id, o.categoria_id, ST_Transform(o.geom, {SRID_METRICO}) AS g,
                   ST_ClusterDBSCAN(ST_Transform(o.geom, {SRID_METRICO}),
                                    eps := %(eps)s, minpoints := %(minp)s) OVER () AS cid
              FROM ocorrencia o {f.sql()}
        ),
        grupos AS (
            SELECT cid, COUNT(*) AS total, ST_Collect(g) AS g,
                   mode() WITHIN GROUP (ORDER BY categoria_id) AS cat_predominante
              FROM pts WHERE cid IS NOT NULL GROUP BY cid
        )
        SELECT g.cid AS cluster, g.total, c.nome AS categoria_predominante, c.cor,
               ROUND((ST_Area(ST_ConvexHull(g.g)) / 1e6)::numeric, 4)::float AS area_km2,
               (SELECT b.nome FROM bairro b
                 WHERE ST_Contains(b.geom, ST_Transform(ST_Centroid(g.g), 4326))) AS bairro,
               ST_AsGeoJSON(ST_Transform(ST_Buffer(ST_ConvexHull(g.g), 25), 4326), 6) AS geojson
          FROM grupos g JOIN categoria c ON c.id = g.cat_predominante
         ORDER BY g.total DESC
    """
    return feature_collection(consultar(sql, f.params))


@app.get("/api/analise/equipamentos")
def ocorrencias_perto_de_equipamentos(
        raio_m: float = Query(200, gt=0, le=2000),
        tipo: Optional[str] = Query(None, pattern="^(ensino|saude)$"),
        prioridade_min: int = Query(3, ge=1, le=3),
        f: Filtros = Depends(filtros_dep)):
    """Escolas/unidades de saúde com ocorrências pendentes de alta prioridade por perto.

    Junção espacial por distância (ST_DWithin em geography) entre a tabela de
    equipamentos e a de ocorrências não resolvidas.
    """
    f.params.update(raio=raio_m, tipo=tipo, pmin=prioridade_min)
    cond = f.sql([
        "o.status <> 'resolvida'",
        "c.prioridade >= %(pmin)s",
        "ST_DWithin(o.geom::geography, e.geom::geography, %(raio)s)",
    ])
    sql = f"""
        SELECT e.id, e.tipo, e.nome,
               (SELECT b.nome FROM bairro b WHERE ST_Contains(b.geom, e.geom) LIMIT 1) AS bairro,
               COUNT(*) AS total,
               json_agg(json_build_object(
                   'id', o.id, 'titulo', o.titulo, 'cor', c.cor, 'status', o.status,
                   'lat', ST_Y(o.geom), 'lng', ST_X(o.geom),
                   'distancia_m', ROUND(ST_Distance(o.geom::geography, e.geom::geography)::numeric)
               ) ORDER BY ST_Distance(o.geom::geography, e.geom::geography)) AS ocorrencias,
               ST_AsGeoJSON(e.geom, 6) AS geojson
          FROM equipamento e
          JOIN ocorrencia o ON true
          JOIN categoria c ON c.id = o.categoria_id
          {cond} AND (%(tipo)s::text IS NULL OR e.tipo = %(tipo)s)
         GROUP BY e.id
         ORDER BY total DESC, e.nome
    """
    return feature_collection(consultar(sql, f.params))


@app.get("/api/analise/estatisticas")
def estatisticas(f: Filtros = Depends(filtros_dep)):
    w = f.sql()
    por_categoria = consultar(f"""
        SELECT c.nome, c.cor, COUNT(*) AS total
          FROM ocorrencia o JOIN categoria c ON c.id = o.categoria_id {w}
         GROUP BY c.nome, c.cor ORDER BY total DESC""", f.params)
    por_status = consultar(f"""
        SELECT o.status::text AS status, COUNT(*) AS total
          FROM ocorrencia o {w} GROUP BY o.status ORDER BY o.status""", f.params)
    por_mes = consultar(f"""
        SELECT to_char(date_trunc('month', o.data_registro), 'YYYY-MM') AS mes, COUNT(*) AS total
          FROM ocorrencia o {w} GROUP BY 1 ORDER BY 1""", f.params)
    geral = consultar_um(f"""
        SELECT COUNT(*) AS total,
               ROUND(AVG(EXTRACT(EPOCH FROM (o.data_resolucao - o.data_registro)) / 86400)
                     FILTER (WHERE o.status = 'resolvida')::numeric, 1)::float
                   AS dias_medios_resolucao
          FROM ocorrencia o {w}""", f.params)
    return {"geral": geral, "por_categoria": por_categoria,
            "por_status": por_status, "por_mes": por_mes}


# ---------------------------------------------------------------------------
# Interface web
# ---------------------------------------------------------------------------
STATIC = Path(__file__).parent / "static"
app.mount("/static", StaticFiles(directory=STATIC), name="static")


@app.get("/")
def index():
    return FileResponse(STATIC / "index.html")
