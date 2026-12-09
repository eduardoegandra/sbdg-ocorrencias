-- =====================================================================
-- SBDG - Ocorrências Urbanas
-- Dados de demonstração
--
-- ATENÇÃO: os limites dos bairros abaixo são APROXIMADOS. Eles são
-- gerados por um diagrama de Voronoi (ST_VoronoiPolygons) a partir de
-- pontos aproximados do centro de cada bairro, recortado por um
-- polígono que envolve a área urbana. Limites oficiais podem ser
-- carregados pela própria interface (Importar bairros - GeoJSON).
-- =====================================================================

-- ---------------------------------------------------------------------
-- Categorias
-- ---------------------------------------------------------------------
INSERT INTO categoria (nome, cor, prioridade) VALUES
    ('Buraco na via',              '#d62728', 3),
    ('Iluminação pública',         '#f0b400', 2),
    ('Lixo / entulho',             '#8c564b', 2),
    ('Vazamento de água',          '#1f77b4', 3),
    ('Esgoto a céu aberto',        '#2ca02c', 3),
    ('Calçada danificada',         '#7f7f7f', 1),
    ('Árvore com risco de queda',  '#17becf', 3),
    ('Sinalização de trânsito',    '#9467bd', 2);

-- ---------------------------------------------------------------------
-- Bairros (Voronoi recortado pela área urbana)
-- ---------------------------------------------------------------------
WITH centros (nome, lon, lat) AS (
    VALUES
        ('Carneirinhos',       -43.1740, -19.8115),
        ('Centro Industrial',  -43.1545, -19.8285),
        ('Baú',                -43.1640, -19.8040),
        ('Loanda',             -43.1825, -19.8250),
        ('Cruzeiro Celeste',   -43.1930, -19.8085),
        ('Satélite',           -43.1580, -19.8460),
        ('Belmonte',           -43.1450, -19.8110),
        ('José Elói',          -43.1980, -19.8270),
        ('Areia Preta',        -43.1720, -19.7930),
        ('Vila Tanque',        -43.1830, -19.8400),
        ('Ipiranga',           -43.2050, -19.8150),
        ('Laranjeiras',        -43.1380, -19.8300),
        ('Novo Cruzeiro',      -43.1880, -19.7960),
        ('Nova Monlevade',     -43.1700, -19.8560),
        ('Sion',               -43.1530, -19.7950)
),
limite AS (
    SELECT ST_GeomFromText(
        'POLYGON((-43.2150 -19.8050, -43.2050 -19.7880, -43.1800 -19.7830,
                  -43.1500 -19.7850, -43.1300 -19.8000, -43.1250 -19.8250,
                  -43.1400 -19.8500, -43.1650 -19.8680, -43.1900 -19.8550,
                  -43.2100 -19.8350, -43.2150 -19.8050))', 4326) AS g
),
pontos AS (
    SELECT nome, ST_SetSRID(ST_MakePoint(lon, lat), 4326) AS p FROM centros
),
voronoi AS (
    SELECT (ST_Dump(
               ST_VoronoiPolygons(ST_Collect(p), 0, (SELECT g FROM limite))
           )).geom AS celula
      FROM pontos
)
INSERT INTO bairro (nome, geom)
SELECT p.nome,
       ST_Multi(ST_CollectionExtract(ST_Intersection(v.celula, l.g), 3))
  FROM voronoi v
  JOIN pontos p ON ST_Contains(v.celula, p.p)
 CROSS JOIN limite l;

-- ---------------------------------------------------------------------
-- Ocorrências aleatórias (reprodutíveis) distribuídas pelos bairros
-- ---------------------------------------------------------------------
SELECT setseed(0.42);

-- Pontos distribuídos uniformemente em cada bairro
WITH pts AS (
    SELECT b.id AS bairro_id,
           (ST_Dump(ST_GeneratePoints(b.geom, 10 + (b.id * 7) % 14, b.id))).geom AS g
      FROM bairro b
),
dados AS (
    SELECT g,
           1 + floor(random() * 8)::int                    AS cat,
           random()                                        AS r_status,
           now() - (random() * interval '180 days')        AS dt,
           random()                                        AS r_res
      FROM pts
)
INSERT INTO ocorrencia (titulo, descricao, categoria_id, status, data_registro, data_resolucao, geom)
SELECT c.nome,
       'Registro de demonstração gerado automaticamente.',
       c.id,
       s.status,
       d.dt,
       CASE WHEN s.status = 'resolvida'
            THEN LEAST(now(), d.dt + d.r_res * interval '30 days') END,
       d.g
  FROM dados d
  JOIN categoria c ON c.id = d.cat
 CROSS JOIN LATERAL (
       SELECT (CASE WHEN d.r_status < 0.45 THEN 'aberta'
                    WHEN d.r_status < 0.70 THEN 'em_andamento'
                    ELSE 'resolvida' END)::status_ocorrencia AS status
 ) s;

-- "Pontos quentes": concentrações de ocorrências de uma mesma categoria
WITH focos (lon, lat, cat, n) AS (
    VALUES
        (-43.1735, -19.8120, 1, 25),   -- buracos no centro (Carneirinhos)
        (-43.1590, -19.8455, 5, 18),   -- esgoto no Satélite
        (-43.1900, -19.8090, 2, 15),   -- iluminação no Cruzeiro Celeste
        (-43.1480, -19.8120, 3, 14)    -- lixo no Belmonte
),
pts AS (
    SELECT f.cat,
           ST_SetSRID(ST_MakePoint(
               f.lon + (random() + random() + random() - 1.5) * 0.0030,
               f.lat + (random() + random() + random() - 1.5) * 0.0030), 4326) AS g,
           now() - (random() * interval '120 days') AS dt,
           random() AS r_status
      FROM focos f, generate_series(1, f.n)
)
INSERT INTO ocorrencia (titulo, descricao, categoria_id, status, data_registro, geom)
SELECT c.nome,
       'Registro de demonstração (foco de concentração).',
       c.id,
       (CASE WHEN p.r_status < 0.6 THEN 'aberta'
             WHEN p.r_status < 0.85 THEN 'em_andamento'
             ELSE 'resolvida' END)::status_ocorrencia,
       p.dt,
       p.g
  FROM pts p
  JOIN categoria c ON c.id = p.cat
 WHERE ST_Within(p.g, (SELECT ST_Union(geom) FROM bairro));
