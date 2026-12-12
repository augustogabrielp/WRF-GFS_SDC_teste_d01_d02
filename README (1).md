# WRF/GFS na Egeon · domínios aninhados de 12 km e 4 km

O [runWRF_GFS.sh](./runWRF_GFS.sh) executa uma previsão meteorológica com o WRF-ARW 4.6.0 a partir do GFS de 0,25°. Informe o **ciclo em UTC** e o **horizonte em horas**. O script prepara os dados, gera os namelists, submete os jobs ao Slurm e verifica as saídas horárias dos dois domínios.

[Executar](#executar-uma-previsão) · [Acompanhar](#acompanhar-a-rodada) · [Verificar as saídas](#verificar-as-saídas) · [Retomar](#retomar-a-partir-do-real) · [Configuração](#configuração-do-modelo)

## Executar uma previsão

Salve o script em `~/BUILD_WRF/` e execute os comandos no **nó de login da Egeon**. O script reúne as quatro etapas em um único comando. A seção [Ambiente da Egeon](#ambiente-da-egeon) descreve a instalação esperada.

```text
./runWRF_GFS.sh YYYYMMDD_HH HORAS
```

- `YYYYMMDD_HH` é a data de inicialização do GFS. Use `00`, `06`, `12` ou `18` UTC.
- `HORAS` é o horizonte da previsão. Use um inteiro de 1 a 384, com ou sem o sufixo `h`.

### 1. Conferir datas e diretórios

```bash
cd ~/BUILD_WRF
chmod +x runWRF_GFS.sh
./runWRF_GFS.sh 20261211_12 12 --plano
```

A opção `--plano` calcula as datas, a quantidade de arquivos do GFS e a pasta de saída sem baixar dados nem submeter jobs. Neste exemplo, os dois domínios começam em **11/12/2026 às 12 UTC** e terminam em **12/12/2026 às 00 UTC**.

### 2. Iniciar a rodada

```bash
cd ~/BUILD_WRF
./runWRF_GFS.sh 20261211_12 12
```

Para reproduzir o exemplo, os arquivos `f000`, `f006` e `f012` do ciclo precisam estar em `data/20261211_12/` ou disponíveis no [NOMADS](https://nomads.ncep.noaa.gov/pub/data/nccf/com/gfs/prod/). Para uma nova previsão, substitua o ciclo nos comandos e nos caminhos.

> **Mantenha a sessão SSH aberta até aparecerem os IDs dos jobs.** O download ocorre no nó de login. O próprio script chama `sbatch` após verificar os arquivos. A partir daí, o Slurm conduz a execução.

| Horizonte | Último GFS | Arquivos GFS | Saídas por domínio | Total de `wrfout` |
|---:|---:|---:|---:|---:|
| 12 h | `f012` | 3 | 13 | 26 |
| 24 h | `f024` | 5 | 25 | 50 |
| 96 h | `f096` | 17 | 97 | 194 |
| 120 h | `f120` | 21 | 121 | 242 |

O GFS fornece os contornos a cada 6 h nesta configuração. Para uma previsão de 25 h, o WPS e o REAL preparam os dados até `f030` e o WRF encerra a integração em 25 h. Cada domínio grava também a hora inicial.

## Acompanhar a rodada

### Download do GFS

Em um segundo terminal, acompanhe o download do ciclo escolhido.

```bash
tail -f ~/BUILD_WRF/data/20261211_12/download.log
```

O script baixa um arquivo por vez. Reaproveita arquivos locais que começam com `GRIB` e terminam com `7777`. Se a transferência for interrompida, repita o comando da rodada. Os arquivos completos que passarem nessa verificação serão reutilizados.

### Fila e dependências

Quando o script informar a pasta de previsão, entre nela. Os exemplos seguintes usam a rodada de 12 h.

```bash
cd ~/BUILD_WRF/WRF-4.6.0/test/em_real/20261211_12/aninhado_12h
cat logs/jobs.txt
squeue -u "$(id -un)"
```

| Job | O que executa | Tarefas | Memória por nó | Tempo máximo |
|---|---|---:|---|---:|
| `gfs_wps` | `geogrid.exe`, `ungrib.exe` e `metgrid.exe` | 1 | 16 GiB | 4 h |
| `gfs_real` | `real.exe` prepara as condições iniciais e de contorno | 4 | Toda a memória alocável | 2 h |
| `gfs_wrf` | `wrf.exe` integra d01 e d02 simultaneamente | 96 | Toda a memória alocável, nó exclusivo | 10 h |

Cada job solicita um nó nas partições `PESQ1,PESQ2`. A dependência `afterok` libera a etapa seguinte após o sucesso da anterior. Enquanto espera, o job pode aparecer como `PD (Dependency)`. Se uma etapa falhar, o Slurm cancela os jobs que dependem do sucesso dela.

### Logs do WPS, REAL e WRF

Na pasta da previsão, use o bloco abaixo para acompanhar as etapas em um único terminal. Ele lê os IDs de `logs/jobs.txt` e funciona também em uma retomada que começa no REAL. Durante a integração, as linhas `Timing for main` mostram a hora simulada nos domínios 1 e 2.

```bash
arquivos=()
while read -r etapa id; do
    arquivos+=("logs/${etapa}-${id}.out" "logs/${etapa}-${id}.err")
    case "$etapa" in
        real) arquivos+=("logs/real-${id}/rsl.error.0000") ;;
        wrf)  arquivos+=("rsl.error.0000") ;;
    esac
done < logs/jobs.txt
tail -n 15 -F "${arquivos[@]}"
```

O `tail -F` avisa quando um arquivo ainda não existe e continua tentando abri-lo. Use `Ctrl+C` para sair do acompanhamento. Para ver apenas a integração dos dois domínios, execute `tail -F rsl.error.0000` na pasta da previsão.

## Verificar as saídas

Os dois domínios gravam os arquivos diretamente em `WRF-4.6.0/test/em_real/<ciclo>/aninhado_<horas>h/`. Na pasta da rodada, confira os estados finais, o tempo gasto, a mensagem de sucesso e o volume de dados.

```bash
ids=$(awk '{print $2}' logs/jobs.txt | paste -sd, -)
sacct -X -j "$ids" --format=JobID,JobName,State%20,Elapsed,ExitCode
grep -H 'SUCCESS COMPLETE WRF' rsl.*.0000
tail -n 5 logs/wrf-*.out
for d in d01 d02; do
    echo "$d"
    find . -maxdepth 1 -type f -name "wrfout_${d}_*" -size +0c | wc -l
    du -ch wrfout_${d}_* | tail -n 1
done
```

Para **12 h**, espere **13 arquivos por domínio**, desde `2026-12-11_12:00:00` até `2026-12-12_00:00:00`. O script procura `SUCCESS COMPLETE WRF` e verifica se cada arquivo horário esperado existe e tem tamanho maior que zero. Após essa conferência, registra `WRF concluído` no log do job. Confirme o estado `COMPLETED` no Slurm.

### Onde ficam os arquivos

Os caminhos abaixo são relativos a `~/BUILD_WRF/`.

| Local | Conteúdo |
|---|---|
| `data/20261211_12/` | GRIB2 do GFS e `download.log`, compartilhados pelos horizontes do mesmo ciclo |
| `WPS/20261211_12/aninhado_12h/` | `namelist.wps`, `geo_em.d0*.nc`, `FILE:*`, `met_em.d0*.nc` e logs do WPS |
| `WRF-4.6.0/test/em_real/20261211_12/aninhado_12h/` | Cópia do script, `namelist.input`, `wrfinput_d01`, `wrfinput_d02`, `wrfbdy_d01`, `wrfout_d01_*`, `wrfout_d02_*` e `rsl.*` do WRF |
| `WRF-4.6.0/test/em_real/20261211_12/aninhado_12h/logs/` | `jobs.txt`, `wps_dir.txt`, arquivos `.out` e `.err` do Slurm e subpasta `real-<ID>/` com os logs do REAL |
| `WRF-4.6.0/test/em_real/20261211_12/anteriores/` | Tentativas anteriores do ciclo, arquivadas com data, hora UTC e identificador do processo |

O REAL também copia os dois `wrfinput` e o `wrfbdy_d01` para a raiz de `em_real/`. As cópias substituídas ficam em `em_real/backup_real/antes-<ID>/`. Para o pós-processamento, use a pasta do ciclo e horizonte desejados.

## Retomar a partir do REAL

Se o WPS terminou e o REAL ou o WRF falhou, aproveite os intermediários existentes. A pasta do WPS pode ganhar um sufixo em execuções repetidas. Recupere o nome exato em `logs/wps_dir.txt` **antes de iniciar a nova tentativa**.

```bash
cd ~/BUILD_WRF
rodada="$HOME/BUILD_WRF/WRF-4.6.0/test/em_real/20261211_12/aninhado_12h"
pasta_wps=$(cat "$rodada/logs/wps_dir.txt")
echo "$pasta_wps"
./runWRF_GFS.sh 20261211_12 12 --desde-real "${pasta_wps##*/}"
```

Para a pasta original, o comando equivalente é `./runWRF_GFS.sh 20261211_12 12 --desde-real aninhado_12h`. O script confere os dois `geo_em` e todos os `met_em` esperados, submete o REAL e inicia o WRF novamente desde a hora zero. Para o exemplo de 12 h, são seis arquivos `met_em`, três por domínio.

**Ao repetir o mesmo ciclo e horizonte**, o script arquiva a tentativa anterior e reserva o caminho fixo para a nova previsão. Ele verifica os IDs registrados na fila antes de mover a pasta. Aguarde o término dos jobs ativos. Se o WPS falhou, repita a execução completa.

### Organizar uma rodada antiga com sufixo

Use `--organizar` somente para uma previsão concluída em uma pasta antiga do WRF. Substitua o último argumento pelo nome existente em `em_real/<ciclo>/`.

```bash
cd ~/BUILD_WRF
./runWRF_GFS.sh 20261211_12 12 --organizar aninhado_12h_real_TwfnYB
```

Esse comando confere as entradas, a mensagem de sucesso e as saídas horárias. Depois arquiva a pasta fixa anterior, se existir, e move a pasta indicada para `aninhado_12h/` sem submeter jobs.

## Configuração do modelo

O script gera os namelists para aninhamento simultâneo com interação nos dois sentidos (`feedback=1`). O d01 recebe os contornos externos do GFS. O d02 recebe os contornos do d01. Ambos usam projeção Lambert conforme, topo em 50 hPa e saída NetCDF horária.

| Parâmetro | d01 | d02 |
|---|---:|---:|
| Espaçamento horizontal | 12 km | 4 km |
| `e_we × e_sn` | 403 × 286 | 361 × 349 |
| `i_parent_start, j_parent_start` | 1, 1 | 144, 71 |
| `parent_grid_ratio` | 1 | 3 |
| Passo de tempo | 60 s | 20 s |
| `e_vert` | 41 | 41 |

Os dois domínios usam os mesmos esquemas físicos. A parametrização de convecção fica ativa **inclusive no d02 de 4 km**.

| Processo | Esquema | Opções do `namelist.input` |
|---|---|---|
| Microfísica | Thompson | `mp_physics=8,8` |
| Radiação de onda curta e longa | RRTMG | `ra_sw_physics=4,4`, `ra_lw_physics=4,4` |
| Camada limite planetária | YSU | `bl_pbl_physics=1,1` |
| Camada superficial | MM5 revisada | `sf_sfclay_physics=1,1` |
| Superfície terrestre | Noah | `sf_surface_physics=2,2` |
| Convecção | New Tiedtke | `cu_physics=16,16` |
| Química | Desativada | `chem_opt=0,0` |

## Ambiente da Egeon

A instalação deve estar acessível pelo nó de login e pelos nós de cálculo. O diretório base padrão é `$HOME/BUILD_WRF`. Use `BUILD_WRF_DIR` para indicar outra raiz por caminho absoluto.

- **WPS 4.5** em `WPS/WPS-4.5/`, com os três executáveis, tabelas, `Vtable.GFS` e `link_grib.csh`. Dados geográficos em `WPS_GEOG/geog/`.
- **WRF 4.6.0** com MPI e aninhamento, executáveis `real.exe` e `wrf.exe` e tabelas em `WRF-4.6.0/test/em_real/`.
- **Sistema** com Bash, C shell para o `link_grib.csh`, GNU coreutils, `curl`, `flock`, `ldd`, `ncdump`, módulos de ambiente e Slurm.
- **Módulos do WPS** carregados pelo job após `module purge` — `mpi` e `netcdf`.
- **Módulos do REAL e do WRF** — `gnu9/9.4.0`, `mpich/3.4.2-ucx`, `phdf5/1.10.8`, `netcdf/4.7.4` e `netcdf-fortran/4.5.3`.

Ajuste o número de tarefas do WRF com `WRF_NTASKS` e os limites de tempo do Slurm com `WPS_TIME`, `REAL_TIME` e `WRF_TIME`. O exemplo abaixo solicita até 12 horas de **tempo de execução** do job WRF para produzir 120 horas de **previsão**.

```bash
cd ~/BUILD_WRF
WRF_NTASKS=96 WRF_TIME=12:00:00 ./runWRF_GFS.sh 20261211_12 120
```

### Diagnóstico rápido

| Sintoma | Onde verificar |
|---|---|
| Falha de DNS ou HTTP no GFS | Consulte `data/<ciclo>/download.log`, confira o ciclo no NOMADS e execute o script no nó de login. |
| Falta de `libpng12.so.0` | Confira o log do WPS. A busca automática do `ungrib.exe` percorre `LIBRARIES/{grib2,usr,libpng-1.2.59,libpng-1.2.50}`. |
| `ncdump` falha com código 127 ao abrir o primeiro `met_em` | Confira `logs/real-<ID>/ncdump.log`. Nessa situação, o REAL assume 34 níveis meteorológicos, 4 níveis de solo e 21 categorias de uso da terra. Confirme esses valores se mudar a fonte de dados. |
| `OUT_OF_MEMORY`, `FAILED` ou `CANCELLED` | Identifique o primeiro job que falhou com `sacct`. Consulte o respectivo `.err` e os arquivos `rsl.*` da etapa. |

[Guia do WRF](https://www2.mmm.ucar.edu/wrf/users/wrf_users_guide/build/html/index.html) · [Esquemas físicos](https://www2.mmm.ucar.edu/wrf/users/wrf_users_guide/build/html/physics.html) · [Slurm — sbatch](https://slurm.schedmd.com/sbatch.html) · [Slurm — sacct](https://slurm.schedmd.com/sacct.html)
