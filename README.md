# SBDG — Ocorrências Urbanas

Projeto Prático da disciplina **CSI803 – Banco de Dados Geográficos** (UFOP / DECSI).

Documento da entrega (PDF): [docs/TP_CSI803_SBDG_Ocorrencias_Urbanas.pdf](docs/TP_CSI803_SBDG_Ocorrencias_Urbanas.pdf)

## Integrantes do grupo

- Eduardo E Gandra
- Livia M Gandra
- Luis Gustavo
- Tiago Henrique

## Problema

Problemas de infraestrutura urbana (buracos na via, iluminação pública queimada,
lixo acumulado, vazamentos, esgoto a céu aberto etc.) costumam ser registrados de
forma dispersa, sem localização precisa e sem visão espacial do conjunto. Isso
dificulta para a prefeitura:

- saber **onde** os problemas se concentram;
- priorizar **bairros** com maior densidade de problemas pendentes;
- identificar **focos** (vários registros do mesmo tipo muito próximos);
- acompanhar o **status** e o tempo de resolução.

## Solução

Um Sistema de Banco de Dados Geográfico com interface web em mapa, no qual é
possível registrar ocorrências clicando no mapa e realizar análises espaciais
executadas no próprio banco (PostGIS), tendo como área de estudo João Monlevade/MG.

| Camada         | Tecnologia                                   |
|----------------|----------------------------------------------|
| SGBD           | PostgreSQL 16 + **PostGIS 3.4**              |
| Backend / API  | Python 3.12 + FastAPI + psycopg 3            |
| Interface      | HTML/JS + **Leaflet** + Leaflet.draw         |
| Implantação    | Docker Compose                               |

### Funcionalidades

- **Mapa** com mapa-base OpenStreetMap ou satélite, bairros, ocorrências, setores
  censitários e escolas/unidades de saúde.
- **Mapa coroplético** dos bairros por **ocorrências por mil habitantes** (população
  do Censo 2022), por ocorrências/km² ou pela população.
- **Cadastro** de ocorrência clicando no mapa; o bairro é atribuído automaticamente
  por gatilho (`ST_Contains`).
- **Alteração de status** (aberta → em andamento → resolvida) e exclusão pelo popup.
- **Filtros** por categoria, status, bairro e período (aplicados a tudo).
- **Análises espaciais**:
  - ocorrências **num raio** a partir de um ponto, ordenadas por distância
    (`ST_DWithin`, `ST_Distance` em `geography`, operador KNN `<->`);
  - ocorrências **dentro de um polígono desenhado** pelo usuário, com área e
    bairros atingidos (`ST_Within`, `ST_Intersects`, `ST_Area`);
  - **grade hexagonal** de densidade (`ST_HexagonGrid`);
  - **detecção de focos** por DBSCAN (`ST_ClusterDBSCAN`, `ST_ConvexHull`);
  - **ocorrências graves perto de escolas e unidades de saúde**: junção espacial
    por distância entre equipamentos e ocorrências pendentes (`ST_DWithin`).
- **Estatísticas** por status, categoria e mês, e tempo médio de resolução.
- **Importação** de limites de bairros a partir de GeoJSON, com reassociação
  automática das ocorrências (`ST_GeomFromGeoJSON`, `ST_MakeValid`) e estimativa da
  população por **interpolação areal** dos setores censitários (`ST_Intersection`).

## Como executar

Pré-requisito: **Docker Desktop** em execução.

```powershell
docker compose up -d --build
```

Acesse **http://localhost:8000**.

Na primeira execução o banco é criado e populado pelos scripts de `db/`.
Para recriar o banco do zero:

```powershell
docker compose down -v
```

```powershell
docker compose up -d --build
```

O PostgreSQL fica exposto em `localhost:5433` (usuário `sbdg`, senha `sbdg`,
banco `ocorrencias`), caso queira inspecionar os dados com outra ferramenta.

## Estrutura

```
sbdg-ocorrencias/
├── docker-compose.yml
├── db/
│   ├── 01_schema.sql     # tabelas, índices GiST, gatilho, função e visão
│   └── 02_seed.sql       # categorias, setores, bairros, escolas/saúde e ocorrências
├── scripts/
│   ├── derivar_dados_ibge.sql      # bairros, população e equipamentos a partir do IBGE
│   └── gerar_ocorrencias_cnefe.sql # gera as ocorrências de demonstração
└── app/
    ├── Dockerfile
    ├── requirements.txt
    ├── main.py           # API REST (todas as consultas espaciais em SQL/PostGIS)
    └── static/           # interface web (Leaflet)
        ├── index.html
        ├── app.js
        └── style.css
```

## Modelo de dados

```
categoria        (id, nome, cor, prioridade)
bairro           (id, nome, populacao, geom MultiPolygon/4326)          -- GiST
setor_censitario (cd_setor, situacao, populacao, domicilios,
                  geom MultiPolygon/4326)                               -- GiST
equipamento      (id, tipo [ensino|saude], nome, geom Point/4326)       -- GiST
ocorrencia       (id, titulo, descricao, categoria_id → categoria,
                  bairro_id → bairro, status, data_registro,
                  data_resolucao, geom Point/4326)                      -- GiST
```

- `trg_ocorrencia_before_save` — ao inserir/mover uma ocorrência, descobre o
  bairro que a contém; ao marcar como resolvida, grava a data de resolução.
- `fn_reatribuir_bairros()` — reassocia todas as ocorrências após importar bairros.
- `fn_estimar_populacao_bairros()` — estima a população de bairros importados por
  interpolação areal dos setores censitários.
- `vw_indicadores_bairro` — população, área (km²), total, pendentes, ocorrências por
  km² e por mil habitantes.

**Sistemas de referência:** os dados são armazenados em WGS 84 (EPSG:4326), que é o
que o Leaflet usa. Cálculos métricos usam `geography` ou são feitos em
**SIRGAS 2000 / UTM 23S (EPSG:31983)**, projeção adequada para a região.

## Endpoints da API

| Método | Rota                          | Descrição                                 |
|--------|-------------------------------|-------------------------------------------|
| GET    | `/api/categorias`             | Lista categorias                          |
| GET    | `/api/bairros`                | Bairros + indicadores (GeoJSON)           |
| POST   | `/api/bairros/importar`       | Importa bairros de um GeoJSON             |
| GET    | `/api/ocorrencias`            | Ocorrências filtradas (GeoJSON)           |
| POST   | `/api/ocorrencias`            | Cria ocorrência                           |
| PATCH  | `/api/ocorrencias/{id}`       | Altera status/dados/posição               |
| DELETE | `/api/ocorrencias/{id}`       | Exclui ocorrência                         |
| GET    | `/api/analise/proximas`       | Ocorrências num raio                      |
| POST   | `/api/analise/area`           | Ocorrências num polígono                  |
| GET    | `/api/analise/hexagonos`      | Grade hexagonal de densidade              |
| GET    | `/api/analise/clusters`       | Focos (DBSCAN)                            |
| GET    | `/api/analise/equipamentos`   | Escolas/saúde com ocorrências por perto   |
| GET    | `/api/setores`                | Setores censitários com população         |
| GET    | `/api/equipamentos`           | Escolas e unidades de saúde               |
| GET    | `/api/analise/estatisticas`   | Estatísticas gerais                       |

Filtros aceitos (query string): `categoria_id` (repetível), `status` (repetível),
`bairro_id`, `inicio`, `fim` (AAAA-MM-DD). Documentação interativa em
http://localhost:8000/docs.

## Origem dos dados

Todos os dados geográficos vêm do **IBGE – Censo Demográfico 2022**:

| Dado | Fonte |
|------|-------|
| Setores censitários (limites, população, domicílios) | [Malha de setores com atributos](https://ftp.ibge.gov.br/Censos/Censo_Demografico_2022/Agregados_por_Setores_Censitarios/malha_com_atributos/setores/) |
| Endereços, bairro de cada endereço, escolas e unidades de saúde | [CNEFE – Cadastro Nacional de Endereços para Fins Estatísticos](https://ftp.ibge.gov.br/Cadastro_Nacional_de_Enderecos_para_Fins_Estatisticos/Censo_Demografico_2022/Arquivos_CNEFE/) |

### Bairros

Não existe malha oficial dos bairros de João Monlevade em formato vetorial: a
[Malha de Bairros do Censo 2022 do IBGE](https://geoftp.ibge.gov.br/organizacao_do_territorio/malhas_territoriais/malhas_de_setores_censitarios__divisoes_intramunicipais/censo_2022/bairros/)
cobre apenas 55 municípios de Minas Gerais (João Monlevade não está entre eles) e o
OpenStreetMap não tem esses limites.

Os **65 bairros** foram reconstruídos combinando os **116 setores censitários
urbanos** (limites oficiais) com os **~40 mil endereços do CNEFE**, cada um com o
bairro informado. O processo, todo em PostGIS, está em
[`scripts/derivar_dados_ibge.sql`](scripts/derivar_dados_ibge.sql):

1. normalização dos nomes das localidades (acentos e grafias divergentes);
2. suavização do bairro de cada endereço pela maioria dos 15 vizinhos mais
   próximos (operador KNN `<->`), eliminando "ilhas";
3. associação de cada endereço ao setor censitário que o contém;
4. setor urbano com **85% ou mais** dos endereços num só bairro vai **inteiro**
   para esse bairro (o limite é o do IBGE); setor misto é dividido pelo diagrama de
   Voronoi dos seus endereços (`ST_VoronoiPolygons`), recortado pelo limite do setor;
5. união das partes por bairro (`ST_Union`).

Assim, a maior parte das divisas segue os limites oficiais dos setores (ruas,
córregos, quadras) e não há vazios entre bairros. Ainda assim, **não são os limites
legais** definidos pela prefeitura; se a prefeitura fornecer a malha oficial, basta
carregá-la pela aba **Importar** (a população é estimada automaticamente).

### População

A população de cada setor (80.187 habitantes no município) é repartida entre os
bairros na proporção dos **domicílios particulares** do CNEFE que cada bairro tem
dentro do setor. Isso permite o indicador **ocorrências por mil habitantes**, mais
justo que ocorrências por km² para comparar bairros densos e esparsos.

### Escolas e unidades de saúde

São os 73 estabelecimentos de ensino e 119 de saúde (públicos e privados)
registrados no CNEFE (espécies 4 e 5), com nome e coordenada.

### Ocorrências

As 294 ocorrências são **fictícias**, apenas para demonstração (não há base pública
de ocorrências do município). Elas ficam sobre endereços reais do CNEFE (com o nome
do logradouro no título), com categoria, status e data sorteados, além de quatro
focos de concentração para a análise de DBSCAN. As datas são relativas ao momento
da carga. Ver [`scripts/gerar_ocorrencias_cnefe.sql`](scripts/gerar_ocorrencias_cnefe.sql).

### Como regerar `db/02_seed.sql`

O seed já contém os dados prontos; os scripts só são necessários para refazer a
derivação:

1. carregue os 122 setores de João Monlevade (`CD_MUN = 3136207`) do arquivo
   `MG_setores_CD2022.zip` (malha com atributos) numa tabela
   `ibge_setor (cd_setor, situacao, tipo, populacao [v0001], domicilios [v0002], geom SRID 4674)`;
2. carregue as colunas 6, 10, 11, 12, 13, 26, 27, 28, 29 e 30 de
   `3136207_JOAO_MONLEVADE.csv` (CNEFE) numa tabela `cnefe (setor, localidade,
   tipo_logr, tit_logr, nome_logr, lat, lng, nv, especie, estab)`;
3. execute `scripts/derivar_dados_ibge.sql` e depois
   `scripts/gerar_ocorrencias_cnefe.sql`.

As tabelas resultantes (`setor_ibge`, `bairro_ibge`, `equipamento_ibge` e
`ocorrencia_demo`) são as que foram escritas no seed.
