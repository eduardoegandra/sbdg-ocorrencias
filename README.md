# SBDG — Ocorrências Urbanas

Projeto Prático da disciplina **CSI803 – Banco de Dados Geográficos** (UFOP / DECSI).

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

- **Mapa** com mapa-base OpenStreetMap ou satélite, bairros e ocorrências.
- **Mapa coroplético** dos bairros pela densidade de ocorrências (ocorrências/km²).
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
  - **detecção de focos** por DBSCAN (`ST_ClusterDBSCAN`, `ST_ConvexHull`).
- **Estatísticas** por status, categoria e mês, e tempo médio de resolução.
- **Importação** de limites de bairros a partir de GeoJSON, com reassociação
  automática das ocorrências (`ST_GeomFromGeoJSON`, `ST_MakeValid`).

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
│   └── 02_seed.sql       # categorias, bairros (CNEFE/IBGE) e ocorrências de exemplo
├── scripts/
│   ├── derivar_bairros_cnefe.sql   # gera os bairros a partir dos endereços do CNEFE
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
categoria (id, nome, cor, prioridade)
bairro    (id, nome, geom MultiPolygon/4326)              -- índice GiST
ocorrencia(id, titulo, descricao, categoria_id → categoria,
           bairro_id → bairro, status, data_registro,
           data_resolucao, geom Point/4326)               -- índice GiST
```

- `trg_ocorrencia_before_save` — ao inserir/mover uma ocorrência, descobre o
  bairro que a contém; ao marcar como resolvida, grava a data de resolução.
- `fn_reatribuir_bairros()` — reassocia todas as ocorrências após importar bairros.
- `vw_indicadores_bairro` — área (km²), total, pendentes e densidade por bairro.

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
| GET    | `/api/analise/estatisticas`   | Estatísticas gerais                       |

Filtros aceitos (query string): `categoria_id` (repetível), `status` (repetível),
`bairro_id`, `inicio`, `fim` (AAAA-MM-DD). Documentação interativa em
http://localhost:8000/docs.

## Origem dos dados

### Bairros

Não existe malha oficial dos bairros de João Monlevade em formato vetorial: a
[Malha de Bairros do Censo 2022 do IBGE](https://geoftp.ibge.gov.br/organizacao_do_territorio/malhas_territoriais/malhas_de_setores_censitarios__divisoes_intramunicipais/censo_2022/bairros/)
cobre apenas 55 municípios de Minas Gerais (João Monlevade não está entre eles) e o
OpenStreetMap não tem esses limites.

Por isso os **65 bairros** foram **derivados do
[CNEFE – Cadastro Nacional de Endereços para Fins Estatísticos](https://ftp.ibge.gov.br/Cadastro_Nacional_de_Enderecos_para_Fins_Estatisticos/Censo_Demografico_2022/Arquivos_CNEFE/)**
(IBGE, Censo 2022), que traz os ~40 mil endereços do município com coordenadas e o
bairro de cada um. O processo, todo em PostGIS, está em
[`scripts/derivar_bairros_cnefe.sql`](scripts/derivar_bairros_cnefe.sql):

1. normalização dos nomes das localidades (acentos e grafias divergentes);
2. suavização do bairro de cada endereço pela maioria dos 15 vizinhos mais
   próximos (operador KNN `<->`), eliminando "ilhas";
3. diagrama de Voronoi dos endereços (`ST_VoronoiPolygons`) em EPSG:31983;
4. dissolução das células por bairro (`ST_Union`);
5. recorte pela mancha urbana (buffer dos endereços com fechamento morfológico).

Cerca de 94% dos endereços do CNEFE ficam dentro do polígono do bairro informado
no cadastro. Os limites refletem a ocupação real, mas **não são os limites legais**
definidos pela prefeitura; se a prefeitura fornecer a malha oficial, basta carregá-la
pela aba **Importar**.

### Ocorrências

As 294 ocorrências são **fictícias**, apenas para demonstração. Elas ficam sobre
endereços reais do CNEFE (com o nome do logradouro no título), com categoria, status
e data sorteados, além de quatro focos de concentração para a análise de DBSCAN. As
datas são relativas ao momento da carga. Ver
[`scripts/gerar_ocorrencias_cnefe.sql`](scripts/gerar_ocorrencias_cnefe.sql).

### Como regerar `db/02_seed.sql`

O seed já contém os dados prontos; os scripts só são necessários para refazer a
derivação. Baixe `3136207_JOAO_MONLEVADE.zip` em
`Arquivos_CNEFE/CSV/Municipio/31_MG/`, carregue as colunas 6, 10, 11, 12, 13, 26, 27
e 28 do CSV numa tabela `cnefe (setor, localidade, tipo_logr, tit_logr, nome_logr,
lat, lng, nv)` e execute os dois scripts da pasta `scripts/`. As tabelas
`bairro_cnefe` e `ocorrencia_demo` resultantes são as que foram escritas no seed.
