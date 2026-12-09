-- =====================================================================
-- SBDG - Ocorrências Urbanas
-- Esquema do banco de dados geográfico (PostgreSQL + PostGIS)
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS postgis;

-- SRID 4326  = WGS 84 (lat/long), usado para armazenar e exibir no mapa
-- SRID 31983 = SIRGAS 2000 / UTM zona 23S (metros), usado em cálculos
--              métricos (área, distância, grades e clusters) na região
--              de João Monlevade - MG.

-- ---------------------------------------------------------------------
-- Categorias de ocorrência
-- ---------------------------------------------------------------------
CREATE TABLE categoria (
    id          SERIAL PRIMARY KEY,
    nome        VARCHAR(60)  NOT NULL UNIQUE,
    cor         CHAR(7)      NOT NULL,          -- cor hexadecimal usada no mapa
    prioridade  SMALLINT     NOT NULL DEFAULT 2 CHECK (prioridade BETWEEN 1 AND 3)
);

-- ---------------------------------------------------------------------
-- Bairros (polígonos)
-- ---------------------------------------------------------------------
CREATE TABLE bairro (
    id         SERIAL PRIMARY KEY,
    nome       VARCHAR(100) NOT NULL UNIQUE,
    populacao  INT,                                   -- habitantes (Censo 2022)
    geom       geometry(MultiPolygon, 4326) NOT NULL
);
CREATE INDEX idx_bairro_geom ON bairro USING GIST (geom);

-- ---------------------------------------------------------------------
-- Setores censitários do IBGE (Censo 2022) com população e domicílios
-- ---------------------------------------------------------------------
CREATE TABLE setor_censitario (
    cd_setor    VARCHAR(15) PRIMARY KEY,
    situacao    VARCHAR(10) NOT NULL,                 -- Urbana / Rural
    populacao   INT NOT NULL,
    domicilios  INT NOT NULL,
    geom        geometry(MultiPolygon, 4326) NOT NULL
);
CREATE INDEX idx_setor_geom ON setor_censitario USING GIST (geom);

-- ---------------------------------------------------------------------
-- Equipamentos públicos/privados: escolas e unidades de saúde (CNEFE)
-- ---------------------------------------------------------------------
CREATE TABLE equipamento (
    id    SERIAL PRIMARY KEY,
    tipo  VARCHAR(10) NOT NULL CHECK (tipo IN ('ensino', 'saude')),
    nome  VARCHAR(120) NOT NULL,
    geom  geometry(Point, 4326) NOT NULL
);
CREATE INDEX idx_equipamento_geom ON equipamento USING GIST (geom);

-- ---------------------------------------------------------------------
-- Ocorrências (pontos)
-- ---------------------------------------------------------------------
CREATE TYPE status_ocorrencia AS ENUM ('aberta', 'em_andamento', 'resolvida');

CREATE TABLE ocorrencia (
    id              SERIAL PRIMARY KEY,
    titulo          VARCHAR(120) NOT NULL,
    descricao       TEXT,
    categoria_id    INT NOT NULL REFERENCES categoria (id),
    bairro_id       INT REFERENCES bairro (id) ON DELETE SET NULL,
    status          status_ocorrencia NOT NULL DEFAULT 'aberta',
    data_registro   TIMESTAMP NOT NULL DEFAULT now(),
    data_resolucao  TIMESTAMP,
    geom            geometry(Point, 4326) NOT NULL
);
CREATE INDEX idx_ocorrencia_geom      ON ocorrencia USING GIST (geom);
CREATE INDEX idx_ocorrencia_categoria ON ocorrencia (categoria_id);
CREATE INDEX idx_ocorrencia_status    ON ocorrencia (status);
CREATE INDEX idx_ocorrencia_data      ON ocorrencia (data_registro);

-- ---------------------------------------------------------------------
-- Gatilho: associa automaticamente a ocorrência ao bairro que a contém
-- (relação topológica ST_Contains) e controla a data de resolução.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_ocorrencia_before_save() RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'INSERT' OR NEW.geom IS DISTINCT FROM OLD.geom THEN
        SELECT b.id INTO NEW.bairro_id
          FROM bairro b
         WHERE ST_Contains(b.geom, NEW.geom)
         ORDER BY ST_Area(b.geom)   -- se houver sobreposição, o menor bairro
         LIMIT 1;
    END IF;

    IF NEW.status = 'resolvida' THEN
        IF NEW.data_resolucao IS NULL THEN
            NEW.data_resolucao := now();
        END IF;
    ELSE
        NEW.data_resolucao := NULL;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_ocorrencia_before_save
BEFORE INSERT OR UPDATE ON ocorrencia
FOR EACH ROW EXECUTE FUNCTION fn_ocorrencia_before_save();

-- ---------------------------------------------------------------------
-- Função para reassociar todas as ocorrências aos bairros
-- (usada após importar novos limites de bairros)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_reatribuir_bairros() RETURNS INT AS $$
DECLARE
    n INT;
BEGIN
    UPDATE ocorrencia o
       SET bairro_id = (SELECT b.id FROM bairro b
                         WHERE ST_Contains(b.geom, o.geom)
                         ORDER BY ST_Area(b.geom) LIMIT 1);
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------
-- Função: estima a população dos bairros sem população informada por
-- interpolação areal a partir dos setores censitários (cada setor
-- contribui na proporção da sua área que cai dentro do bairro).
-- Usada após importar novos limites de bairros.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_estimar_populacao_bairros() RETURNS INT AS $$
DECLARE
    n INT;
BEGIN
    UPDATE bairro b
       SET populacao = (
           SELECT ROUND(COALESCE(SUM(s.populacao
                        * ST_Area(ST_Intersection(s.geom, b.geom)::geography)
                        / NULLIF(ST_Area(s.geom::geography), 0)), 0))
             FROM setor_censitario s
            WHERE ST_Intersects(s.geom, b.geom))
     WHERE b.populacao IS NULL;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------
-- Visão: indicadores por bairro (área, população, ocorrências por km²
-- e por mil habitantes)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_indicadores_bairro AS
SELECT b.id,
       b.nome,
       b.populacao,
       ROUND((ST_Area(b.geom::geography) / 1e6)::numeric, 3)               AS area_km2,
       COUNT(o.id)                                                         AS total,
       COUNT(o.id) FILTER (WHERE o.status <> 'resolvida')                  AS pendentes,
       ROUND((COUNT(o.id) / NULLIF(ST_Area(b.geom::geography) / 1e6, 0))::numeric, 2)
                                                                           AS densidade_km2,
       ROUND((COUNT(o.id) * 1000.0 / NULLIF(b.populacao, 0))::numeric, 2)  AS taxa_mil_hab
  FROM bairro b
  LEFT JOIN ocorrencia o ON o.bairro_id = b.id
 GROUP BY b.id;
