-- =====================================================================
-- Geração das ocorrências de DEMONSTRAÇÃO sobre endereços reais do CNEFE.
-- Executar depois de derivar_bairros_cnefe.sql (usa as tabelas cnefe e
-- cnefe_nome). Resultado: tabela "ocorrencia_demo", usada para escrever
-- db/02_seed.sql. As ocorrências são fictícias; apenas a localização
-- (endereço) e o nome do logradouro vêm do CNEFE.
-- =====================================================================

DROP TABLE IF EXISTS ocorrencia_demo;
SELECT setseed(0.42);

CREATE TABLE ocorrencia_demo AS
WITH ender AS (
    SELECT c.lat, c.lng, n.nome AS bairro,
           initcap(trim(concat_ws(' ', c.tipo_logr, nullif(c.tit_logr, ''), c.nome_logr))) AS logradouro,
           ST_Transform(ST_SetSRID(ST_MakePoint(c.lng, c.lat), 4326), 31983) AS g
      FROM cnefe c JOIN cnefe_nome n ON n.bruto = c.localidade
     WHERE c.nv = 1 AND c.nome_logr <> ''
),
-- ocorrências espalhadas pela cidade (proporcionais à densidade de endereços)
-- obs.: os endereços são sorteados primeiro (CTE materializada) e os atributos
-- aleatórios só depois; se random() aparecer na lista do SELECT junto com
-- ORDER BY random(), o PostgreSQL reaproveita o mesmo valor sorteado.
espalhadas AS MATERIALIZED (
    SELECT lat, lng, logradouro, NULL::int AS cat, 1.0 AS peso
      FROM ender ORDER BY random() LIMIT 230
),
-- focos de concentração: (bairro, categoria, quantidade, raio em metros)
focos (bairro, cat, n, raio) AS (
    VALUES ('Carneirinhos', 1, 22, 220), ('Satélite', 5, 16, 200),
           ('Cruzeiro Celeste', 2, 14, 200), ('Belmonte', 3, 12, 180)
),
centros AS (
    SELECT f.*, (SELECT e.g FROM ender e
                  WHERE e.bairro = f.bairro
                  ORDER BY e.g <-> (SELECT ST_Centroid(ST_Collect(e2.g)) FROM ender e2
                                     WHERE e2.bairro = f.bairro)
                  LIMIT 1) AS centro
      FROM focos f
),
concentradas AS MATERIALIZED (
    SELECT s.lat, s.lng, s.logradouro, c.cat, 0.6 AS peso
      FROM centros c
      CROSS JOIN LATERAL (
            SELECT e.lat, e.lng, e.logradouro FROM ender e
             WHERE ST_DWithin(e.g, c.centro, c.raio)
             ORDER BY random() LIMIT c.n) s
)
SELECT lat, lng, logradouro, cat,
       (CASE WHEN r < 0.45 THEN 'aberta' WHEN r < 0.70 THEN 'em_andamento'
             ELSE 'resolvida' END) AS status,
       round((random() * 180)::numeric, 2) AS dias_atras,
       round((random() * 30)::numeric, 2)  AS dias_para_resolver
  FROM (SELECT lat, lng, logradouro,
               COALESCE(cat, 1 + floor(random() * 8)::int) AS cat,
               random() * peso AS r
          FROM (SELECT * FROM espalhadas UNION ALL SELECT * FROM concentradas) u) t;
