-- =====================================================================
-- Derivação dos limites dos bairros de João Monlevade a partir do
-- CNEFE - Cadastro Nacional de Endereços para Fins Estatísticos
-- (IBGE, Censo Demográfico 2022).
--
-- Não há malha oficial de bairros de João Monlevade publicada em formato
-- vetorial (a malha de bairros do IBGE 2022 não inclui o município).
-- O CNEFE, porém, traz cada endereço com coordenada e o bairro/localidade
-- informado. Este script reconstrói os polígonos dos bairros assim:
--
--   1. normaliza os nomes de localidade (acentos e erros de digitação);
--   2. suaviza rótulos isolados pela maioria dos 15 vizinhos mais próximos
--      (remove "ilhas" causadas por endereços com bairro divergente);
--   3. cria um diagrama de Voronoi dos endereços (SIRGAS 2000 / UTM 23S);
--   4. dissolve as células por bairro;
--   5. recorta pela mancha urbana (buffer dos endereços) e remove fragmentos.
--
-- Pré-requisito: tabela "cnefe" carregada com as colunas
--   (setor, localidade, tipo_logr, tit_logr, nome_logr, lat, lng, nv)
-- a partir de 3136207_JOAO_MONLEVADE.csv (colunas 6,10,11,12,13,26,27,28).
-- Resultado: tabela "bairro_cnefe (nome, geom MultiPolygon/4326)".
-- =====================================================================

DROP TABLE IF EXISTS cnefe_nome, cnefe_pt, cnefe_cel, bairro_cnefe;

-- 1. Nomes -------------------------------------------------------------
CREATE TABLE cnefe_nome (bruto text PRIMARY KEY, nome text NOT NULL);
INSERT INTO cnefe_nome VALUES
 ('ABM','ABM'), ('ACLIMACAO','Aclimação'), ('ALVORADA','Alvorada'),
 ('AREIA PRETA','Areia Preta'), ('BAU','Baú'), ('BELMONTE','Belmonte'),
 ('BOA VISTA','Boa Vista'), ('CAMPO ALEGRE','Campo Alegre'),
 ('CAMPOS ELISIOS','Campos Elísios'), ('CARNEIRINHOS','Carneirinhos'),
 ('CASTELO','Castelo'), ('CENTRO INDUSTRIAL','Centro Industrial'),
 ('CIDADE NOVA','Cidade Nova'), ('CRUZEIRO CELESTE','Cruzeiro Celeste'),
 ('ERNESTINA GRACIANA','Ernestina Graciana'), ('ESTANCIA BURIAN','Estância Burian'),
 ('ESTRELA DALVA','Estrela Dalva'), ('INDUSTRIAL','Industrial'),
 ('IPIRANGA','Ipiranga'), ('JACUI','Jacuí'), ('JOSE DE ALENCAR','José de Alencar'),
 ('JOSE ELOI','José Elói'), ('JUSCELINO KUBITSCHEK','Juscelino Kubitschek'),
 ('JUECELINO KUBITSCHEK','Juscelino Kubitschek'), ('LARANJEIRAS','Laranjeiras'),
 ('LOANDA','Loanda'), ('LOURDES','Lourdes'), ('LUCILIA','Lucília'),
 ('MANGABEIRAS','Mangabeiras'), ('METALURGICO','Metalúrgico'),
 ('NOSSA SENHORA DA CONCEICAO','Nossa Senhora da Conceição'),
 ('NOSSA SENHORA DO ROSARIO','Nossa Senhora do Rosário'),
 ('N SRA DO ROSARIO','Nossa Senhora do Rosário'),
 ('NOVA ACLIMACAO','Nova Aclimação'), ('NOVA CACHOEIRINHA','Nova Cachoeirinha'),
 ('NOVA ESPERANCA','Nova Esperança'), ('NOVA MONLEVADE','Nova Monlevade'),
 ('NOVO CRUZEIRO','Novo Cruzeiro'), ('NOVO HORIZONTE','Novo Horizonte'),
 ('PAINEIRAS','Paineiras'), ('PALMARES','Palmares'), ('PEDREIRA','Pedreira'),
 ('PETROPOLIS','Petrópolis'), ('PLANALTO','Planalto'),
 ('PRIMEIRO DE MAIO','Primeiro de Maio'), ('PROMORAR','Promorar'),
 ('RECANTO PARAISO','Recanto Paraíso'), ('REPUBLICA','República'),
 ('ROSARIO','Rosário'), ('SANTA BARBARA','Santa Bárbara'),
 ('SANTA CECILIA','Santa Cecília'), ('SANTA CRUZ','Santa Cruz'),
 ('SANTO HIPOLITO','Santo Hipólito'), ('SAO BENEDITO','São Benedito'),
 ('SAO GERALDO','São Geraldo'), ('SAO JOAO','São João'), ('SAO JORGE','São Jorge'),
 ('SATELITE','Satélite'), ('SERRA DO EGITO','Serra do Egito'), ('SION','Sion'),
 ('TANQUINHO','Tanquinho'), ('TANQUINHO II','Tanquinho II'),
 ('TERESOPOLIS','Teresópolis'), ('TERSOPOLIS','Teresópolis'),
 ('VALE DA SERRA','Vale da Serra'), ('VALE DO SOL','Vale do Sol'),
 ('VERA CRUZ','Vera Cruz'), ('VILA TANQUE','Vila Tanque');
-- Localidades com menos de ~30 endereços ou nomes ambíguos ficam de fora
-- e são absorvidas pelos bairros vizinhos.

-- 2. Pontos com rótulo suavizado ---------------------------------------
CREATE TABLE cnefe_pt AS
SELECT DISTINCT ON (ST_SnapToGrid(g, 1))
       n.nome AS nome_original, g
  FROM (SELECT localidade, ST_Transform(ST_SetSRID(ST_MakePoint(lng, lat), 4326), 31983) AS g
          FROM cnefe WHERE nv <= 2) c
  JOIN cnefe_nome n ON n.bruto = c.localidade;
ALTER TABLE cnefe_pt ADD COLUMN id serial PRIMARY KEY, ADD COLUMN nome text;
CREATE INDEX ON cnefe_pt USING gist (g);
ANALYZE cnefe_pt;

UPDATE cnefe_pt p
   SET nome = (SELECT v.nome_original
                 FROM (SELECT q.nome_original FROM cnefe_pt q
                        ORDER BY q.g <-> p.g LIMIT 15) v
                GROUP BY v.nome_original ORDER BY count(*) DESC LIMIT 1);

-- 3. Voronoi dos endereços ----------------------------------------------
CREATE TABLE cnefe_cel AS
SELECT (ST_Dump(ST_VoronoiPolygons(ST_Collect(g), 0,
                ST_Expand(ST_Extent(g)::geometry, 500)))).geom AS cel
  FROM cnefe_pt;
CREATE INDEX ON cnefe_cel USING gist (cel);

-- 4 e 5. Dissolve por bairro e recorte pela mancha urbana ----------------
CREATE TABLE bairro_cnefe AS
WITH mancha AS (
    -- buffer dos endereços com "fechamento" morfológico para preencher vazios
    SELECT ST_Buffer(ST_Buffer(ST_Buffer(ST_Collect(g), 90, 4), 120, 4), -120, 4) AS g
      FROM cnefe_pt
),
dissolvido AS (
    SELECT p.nome, ST_Union(c.cel) AS g
      FROM cnefe_cel c JOIN cnefe_pt p ON ST_Contains(c.cel, p.g)
     GROUP BY p.nome
),
recortado AS (
    SELECT d.nome, (ST_Dump(ST_Intersection(d.g, m.g))).geom AS g
      FROM dissolvido d, mancha m
),
partes AS (
    -- mantém a parte principal de cada bairro e as demais com área relevante
    SELECT nome, g,
           rank() OVER (PARTITION BY nome ORDER BY ST_Area(g) DESC) AS ordem
      FROM recortado WHERE ST_GeometryType(g) = 'ST_Polygon'
)
SELECT nome,
       ST_Multi(ST_Transform(ST_ReducePrecision(ST_Union(g), 0.5), 4326))::geometry(MultiPolygon, 4326) AS geom
  FROM partes
 WHERE ordem = 1 OR ST_Area(g) > 20000
 GROUP BY nome;
