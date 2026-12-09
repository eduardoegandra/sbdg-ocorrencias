-- =====================================================================
-- Derivação dos dados de João Monlevade a partir de bases do IBGE
-- (Censo Demográfico 2022):
--   * Malha de setores censitários com atributos (população, domicílios);
--   * CNEFE - Cadastro Nacional de Endereços para Fins Estatísticos
--     (cada endereço com coordenada, bairro/localidade e espécie).
--
-- Não há malha oficial de bairros de João Monlevade em formato vetorial
-- (a malha de bairros do IBGE 2022 não inclui o município). Os bairros são
-- reconstruídos combinando as duas bases:
--
--   1. normaliza os nomes de localidade do CNEFE (acentos, grafias);
--   2. suaviza o bairro de cada endereço pela maioria dos 15 vizinhos;
--   3. associa cada endereço ao setor censitário que o contém;
--   4. setor urbano com >= 85% dos endereços num bairro vai inteiro para
--      ele (limite oficial do IBGE); setor misto é dividido pelo Voronoi
--      dos seus endereços, recortado pelo limite do setor;
--   5. une as partes por bairro;
--   6. reparte a população de cada setor entre os bairros pela proporção
--      de domicílios particulares;
--   7. extrai escolas (espécie 4) e unidades de saúde (espécie 5).
--
-- Pré-requisitos (ver README):
--   ibge_setor (cd_setor, situacao, tipo, populacao, domicilios, geom 4674)
--   cnefe (setor, localidade, tipo_logr, tit_logr, nome_logr, lat, lng, nv,
--          especie, estab)  -- colunas 6,10,11,12,13,26,27,28,29,30 do CSV
-- Resultados: bairro_ibge, setor_ibge, equipamento_ibge.
-- =====================================================================

DROP TABLE IF EXISTS cnefe_nome, cnefe_pt, setor_ibge, setor_bairro,
                     bairro_pedaco, bairro_ibge, equipamento_ibge;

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

-- 2. Endereços com rótulo suavizado -------------------------------------
-- cada endereço recebe o bairro da maioria dos seus 15 vizinhos mais
-- próximos (operador KNN <->), eliminando "ilhas" de bairro divergente
CREATE TABLE cnefe_pt AS
SELECT DISTINCT ON (ST_SnapToGrid(g, 1))
       n.nome AS nome_original, especie, g
  FROM (SELECT localidade, especie,
               ST_Transform(ST_SetSRID(ST_MakePoint(lng, lat), 4326), 31983) AS g
          FROM cnefe WHERE nv <= 2) c
  JOIN cnefe_nome n ON n.bruto = c.localidade;
ALTER TABLE cnefe_pt ADD COLUMN id serial PRIMARY KEY, ADD COLUMN nome text,
                     ADD COLUMN cd_setor text;
CREATE INDEX ON cnefe_pt USING gist (g);
ANALYZE cnefe_pt;

UPDATE cnefe_pt p
   SET nome = (SELECT v.nome_original
                 FROM (SELECT q.nome_original FROM cnefe_pt q
                        ORDER BY q.g <-> p.g LIMIT 15) v
                GROUP BY v.nome_original ORDER BY count(*) DESC LIMIT 1);

-- 3. Setores censitários (malha oficial do IBGE) ------------------------
CREATE TABLE setor_ibge AS
SELECT cd_setor, situacao, populacao, domicilios,
       ST_Transform(geom, 31983) AS g
  FROM ibge_setor;
CREATE INDEX ON setor_ibge USING gist (g);

UPDATE cnefe_pt p SET cd_setor = s.cd_setor
  FROM setor_ibge s WHERE ST_Intersects(s.g, p.g);

-- 4. Atribuição de cada setor urbano a bairros --------------------------
-- participação de cada bairro nos endereços do setor
CREATE TABLE setor_bairro AS
SELECT cd_setor, nome, count(*) AS n,
       count(*)::numeric / sum(count(*)) OVER (PARTITION BY cd_setor) AS fracao
  FROM cnefe_pt WHERE cd_setor IS NOT NULL
 GROUP BY cd_setor, nome;

CREATE TABLE bairro_pedaco (nome text, g geometry);

-- 4a. setores "puros" (>= 85% de um bairro): o setor inteiro vai para ele
INSERT INTO bairro_pedaco
SELECT sb.nome, s.g
  FROM setor_ibge s
  JOIN setor_bairro sb ON sb.cd_setor = s.cd_setor AND sb.fracao >= 0.85
 WHERE s.situacao = 'Urbana';

-- 4b. setores urbanos sem endereços: bairro do endereço mais próximo
INSERT INTO bairro_pedaco
SELECT (SELECT p.nome FROM cnefe_pt p ORDER BY p.g <-> ST_PointOnSurface(s.g) LIMIT 1), s.g
  FROM setor_ibge s
 WHERE s.situacao = 'Urbana'
   AND NOT EXISTS (SELECT 1 FROM setor_bairro sb WHERE sb.cd_setor = s.cd_setor);

-- 4c. setores mistos: Voronoi dos endereços do setor, dissolvido por
--     bairro e recortado pelo limite do setor
INSERT INTO bairro_pedaco
SELECT v.nome, ST_Intersection(ST_Union(v.cel), s.g)
  FROM setor_ibge s
  CROSS JOIN LATERAL (
        SELECT p.nome, c.cel
          FROM (SELECT (ST_Dump(ST_VoronoiPolygons(ST_Collect(q.g), 0,
                                ST_Expand(s.g, 100)))).geom AS cel
                  FROM cnefe_pt q WHERE q.cd_setor = s.cd_setor) c
          JOIN cnefe_pt p ON p.cd_setor = s.cd_setor AND ST_Contains(c.cel, p.g)) v
 WHERE s.situacao = 'Urbana'
   AND NOT EXISTS (SELECT 1 FROM setor_bairro sb
                    WHERE sb.cd_setor = s.cd_setor AND sb.fracao >= 0.85)
 GROUP BY v.nome, s.cd_setor, s.g;

-- 5. União por bairro ----------------------------------------------------
CREATE TABLE bairro_ibge AS
WITH partes AS (
    SELECT nome, (ST_Dump(ST_CollectionExtract(ST_MakeValid(g), 3))).geom AS g
      FROM bairro_pedaco
),
unidos AS (
    SELECT nome, (ST_Dump(ST_Union(ST_ReducePrecision(g, 0.5)))).geom AS g
      FROM partes GROUP BY nome
)
SELECT nome,
       ST_Multi(ST_Transform(ST_Union(g), 4326))::geometry(MultiPolygon, 4326) AS geom
  FROM unidos
 WHERE ST_Area(g) > 500           -- descarta fragmentos minúsculos
 GROUP BY nome;

-- 6. População por bairro ------------------------------------------------
-- a população de cada setor é repartida entre os bairros na proporção dos
-- domicílios particulares (espécie 1 do CNEFE) de cada bairro no setor
ALTER TABLE bairro_ibge ADD COLUMN populacao int;
WITH dom AS (
    SELECT p.cd_setor, b.nome, count(*) AS n,
           sum(count(*)) OVER (PARTITION BY p.cd_setor) AS total
      FROM cnefe_pt p
      JOIN bairro_ibge b ON ST_Contains(b.geom, ST_Transform(p.g, 4326))
     WHERE p.especie = 1 AND p.cd_setor IS NOT NULL
     GROUP BY p.cd_setor, b.nome
)
UPDATE bairro_ibge b
   SET populacao = (SELECT round(sum(s.populacao * d.n / d.total))
                      FROM dom d JOIN setor_ibge s ON s.cd_setor = d.cd_setor
                     WHERE d.nome = b.nome);

-- 7. Escolas e unidades de saúde (espécies 4 e 5 do CNEFE) --------------
CREATE TABLE equipamento_ibge AS
SELECT DISTINCT ON (especie, estab, round(lat::numeric, 4), round(lng::numeric, 4))
       CASE especie WHEN 4 THEN 'ensino' ELSE 'saude' END AS tipo,
       initcap(estab) AS nome, lat, lng
  FROM cnefe
 WHERE especie IN (4, 5) AND estab <> '';
