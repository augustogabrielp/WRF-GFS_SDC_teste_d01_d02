#!/usr/bin/env bash
# Egeon | WRF-ARW 4.6.0 | d01 12 km + d02 4 km (aninhamento simultâneo)
# ./runWRF_GFS.sh YYYYMMDD_HH horas [--plano | --desde-real pasta_WPS_do_ciclo | --organizar pasta_WRF_antiga]
# Exemplo após falha do REAL: ./runWRF_GFS.sh 20261211_12 12 --desde-real aninhado_12h
# --organizar incorpora uma previsão antiga concluída, sem executar o modelo.
# A saída ativa usa sempre em_real/YYYYMMDD_HH/aninhado_<horas>h.
# Ajustes opcionais: BUILD_WRF_DIR, WRF_NTASKS, WRF_TIME, WPS_TIME, REAL_TIME.
set -eo pipefail
falha() { echo "Erro: $*" >&2; exit 1; }
[[ $# -ge 2 ]] || falha "Uso: $0 YYYYMMDD_HH horas [--plano]"
ciclo=$1
prazo=${2%h}
[[ $ciclo =~ ^[0-9]{8}_(00|06|12|18)$ ]] || falha "Ciclo GFS inválido. Use YYYYMMDD_HH em UTC (00, 06, 12 ou 18)."
[[ $prazo =~ ^[0-9]{1,3}$ ]] || falha "Informe um número inteiro de horas (1 a 384)."
horas=$((10#$prazo))
(( horas >= 1 && horas <= 384 )) || falha "O horizonte do GFS precisa estar entre 1 e 384 h."
inicio=$(date -u -d "${ciclo:0:4}-${ciclo:4:2}-${ciclo:6:2} ${ciclo:9:2}:00Z" +%s)
[[ $(date -u -d "@$inicio" +%Y%m%d_%H) == "$ciclo" ]] || falha "Data inválida."
# Para um prazo ímpar ou fora do múltiplo de 6, o REAL precisa do contorno seguinte.
limite_gfs=$(( (horas + 5) / 6 * 6 ))
instante() { date -u -d "@$((inicio + $1 * 3600))" "+${2:-%Y-%m-%d_%H:%M:%S}"; }
base=${6:-${BUILD_WRF_DIR:-$HOME/BUILD_WRF}}
wps="$base/WPS/WPS-4.5"
geog="$base/WPS_GEOG/geog"
em_real="$base/WRF-4.6.0/test/em_real"
dados="$base/data/$ciclo"
nt_wrf=${WRF_NTASKS:-96}
[[ $nt_wrf =~ ^[1-9][0-9]*$ ]] || falha "WRF_NTASKS inválido."
etapa=${3:-submeter}

arquivo_gfs() { printf '%s/gfs.t%sz.pgrb2.0p25.f%03d' "$dados" "${ciclo:9:2}" "$1"; }
grib_valido() {
    [[ -s $1 ]] && { head -c 4 "$1"; tail -c 4 "$1"; } | LC_ALL=C grep -qx 'GRIB7777'
}
baixar_gfs() (
    # Rodadas com a mesma data podem compartilhar o cache sem ler downloads parciais.
    exec 8>"$dados/.baixar_gfs.lock"
    flock 8
    local url arq tmp=''
    trap '[[ -z $tmp ]] || rm -f -- "$tmp"' EXIT
    url="https://nomads.ncep.noaa.gov/pub/data/nccf/com/gfs/prod/gfs.${ciclo:0:8}/${ciclo:9:2}/atmos"
    for ((h=0; h<=limite_gfs; h+=6)); do
        arq=$(arquivo_gfs "$h")
        if grib_valido "$arq"; then echo "GFS disponível: ${arq##*/}"; continue; fi
        tmp=$(mktemp "$dados/.gfs.XXXXXXXX")
        echo "Baixando $url/${arq##*/}"
        curl --fail --location --silent --show-error --connect-timeout 30 --retry 4 --retry-delay 5 \
             --output "$tmp" "$url/${arq##*/}" || falha "Download de ${arq##*/} falhou. Confira a publicação do ciclo e a conexão do nó de login."
        grib_valido "$tmp" || falha "Assinatura GRIB inválida: ${arq##*/}"
        mv -fT -- "$tmp" "$arq"
        tmp=''
    done
)

exigir() { [[ -s $1 ]] || falha "Arquivo ausente ou vazio: $1"; }
conferir_wps() {
    local pasta=$1 d h validade
    for d in d01 d02; do exigir "$pasta/geo_em.$d.nc"; done
    for ((h=0; h<=limite_gfs; h+=6)); do
        validade=$(instante "$h")
        for d in d01 d02; do exigir "$pasta/met_em.$d.$validade.nc"; done
    done
}

conferir_previsao() {
    local pasta=$1 h tempo d
    grep -H 'SUCCESS COMPLETE WRF' "$pasta"/rsl.*.0000 || falha "O WRF ainda não registrou sucesso em $pasta."
    for ((h=0; h<=horas; h++)); do
        tempo=$(instante "$h")
        for d in d01 d02; do exigir "$pasta/wrfout_${d}_$tempo"; done
    done
}

# O bloqueio protege submissões concorrentes. A fila protege os jobs após o sbatch.
verificar_fila() {
    local fila pasta etapa_job id
    fila=$(squeue --noheader --user="$(id -un)" --format='%i' | awk '{print $1}') || falha "Não foi possível consultar a fila do Slurm."
    for pasta in "$rodada" "${rodada}"_*; do
        [[ -f $pasta/logs/jobs.txt ]] || continue
        while read -r etapa_job id; do
            if [[ $id =~ ^[0-9]+$ ]] && grep -Fxq "$id" <<< "$fila"; then
                falha "Job $id ($etapa_job) ainda na fila em $pasta. Aguarde o término."
            fi
        done < "$pasta/logs/jobs.txt"
    done
}

instalar_rodada() {
    local origem=$1 anteriores="$em_real/$ciclo/anteriores" backup=''
    if [[ -e $rodada ]]; then
        [[ -d $rodada ]] || falha "Diretório de destino inválido: $rodada"
        mkdir -p "$anteriores"
        backup="$anteriores/${nome}_$(date -u +%Y%m%d_%H%M%S)_$$"
        mv -T -- "$rodada" "$backup"
    fi
    if ! mv -T -- "$origem" "$rodada"; then
        if [[ -n $backup ]]; then mv -T -- "$backup" "$rodada"; fi
        falha "Não foi possível mover $origem para $rodada."
    fi
    if [[ -n $backup ]]; then echo "Tentativa anterior preservada em $backup"; fi
}

if [[ $etapa == --plano || $etapa == submeter || $etapa == --desde-real || $etapa == --organizar ]]; then
    nome="aninhado_${horas}h"
    rodada="$em_real/$ciclo/$nome"
    case "$etapa" in
        --desde-real)
            [[ $# == 4 && $4 =~ ^${nome}(_[[:alnum:]]+)?$ ]] || falha "Informe --desde-real $nome ou o nome com sufixo da pasta WPS."
            ;;
        --organizar)
            [[ $# == 4 && $4 =~ ^${nome}_(real_)?[[:alnum:]]+$ ]] || falha "Informe a pasta antiga, por exemplo ${nome}_real_TwfnYB."
            ;;
        *) (( $# <= 3 )) || falha "Argumentos em excesso." ;;
    esac
    echo "Previsão: $rodada"
    if [[ $etapa == --organizar ]]; then
        origem="$em_real/$ciclo/$4"
        [[ -d $origem && ! -L $origem ]] || falha "Pasta de origem inválida: $origem"
    else
        printf 'Ciclo %s UTC | WRF até %s UTC (%d h) | GFS até f%03d (%d arquivos)\n' \
            "$ciclo" "$(instante "$horas")" "$horas" "$limite_gfs" "$((limite_gfs/6+1))"
        echo "d01 403 x 286 a 12 km | d02 361 x 349 a 4 km | saída horária em ambos"
        [[ $etapa != --plano ]] || exit 0
        [[ -x $em_real/real.exe && -x $em_real/wrf.exe ]] || falha "Confira o WRF em $em_real."
        command -v sbatch >/dev/null || falha "sbatch ausente."
    fi
    mkdir -p "$em_real/$ciclo"
    exec 7>"$em_real/$ciclo/.$nome.lock"
    flock -n 7 || falha "Outra operação em andamento para $ciclo/$nome."
    verificar_fila
    [[ ! -L $rodada ]] || falha "O destino é um link simbólico: $rodada"
    if [[ $etapa == --organizar ]]; then
        for arq in namelist.input wrfinput_d01 wrfinput_d02 wrfbdy_d01; do exigir "$origem/$arq"; done
        conferir_previsao "$origem"
        instalar_rodada "$origem"
        echo "Previsão concluída organizada em $rodada"
        exit 0
    fi
    if [[ $etapa == --desde-real ]]; then
        trabalho="$base/WPS/$ciclo/$4"
        conferir_wps "$trabalho"
    else
        [[ -d $geog && -x $wps/geogrid.exe && -x $wps/ungrib.exe && -x $wps/metgrid.exe ]] || falha "Confira o WPS em $base."
        mkdir -p "$dados" "$base/WPS/$ciclo"
        echo "Preparando GFS em $(hostname). Log em $dados/download.log"
        baixar_gfs 2>&1 | tee -a "$dados/download.log"
        echo "GFS pronto. Submetendo os jobs."
        # O WPS conserva os intermediários que os logs de rodadas antigas referenciam.
        trabalho="$base/WPS/$ciclo/$nome"
        if [[ -e $trabalho ]]; then
            trabalho=$(mktemp -d "$base/WPS/$ciclo/${nome}_XXXXXX")
        else
            mkdir "$trabalho"
        fi
    fi
    # Prepara a nova pasta antes de arquivar a anterior, inclusive se $0 estiver nela.
    nova=$(mktemp -d "$em_real/$ciclo/.$nome.XXXXXX")
    mkdir "$nova/logs"
    cp -- "$0" "$nova/runWRF_GFS.sh"
    echo "$trabalho" > "$nova/logs/wps_dir.txt"
    instalar_rodada "$nova"
    submeter() {
        local nome=$1 tarefas=$2 tempo=$3
        shift 3
        local id
        id=$(sbatch --parsable --job-name="gfs_$nome" --partition=PESQ1,PESQ2 \
              --nodes=1 --ntasks="$tarefas" --cpus-per-task=1 --time="$tempo" \
              --chdir="$rodada" --output="$rodada/logs/$nome-%j.out" --error="$rodada/logs/$nome-%j.err" \
              "$@" "$rodada/runWRF_GFS.sh" "$ciclo" "$horas" "$nome" "$rodada" "$trabalho" "$base")
        id=${id%%;*}
        [[ $id =~ ^[0-9]+$ ]] || falha "Resposta de sbatch inesperada: $id"
        echo "$nome $id" >> "$rodada/logs/jobs.txt"
        echo "$id"
    }
    echo "WPS: $trabalho"
    dependencia=()
    if [[ $etapa == submeter ]]; then
        wps_id=$(submeter wps 1 "${WPS_TIME:-04:00:00}" --mem=16G)
        echo "WPS: job $wps_id"
        dependencia=(--dependency="afterok:$wps_id" --kill-on-invalid-dep=yes)
    fi
    # No Slurm, zero solicita toda a memória alocável do nó para as 4 tarefas.
    real_id=$(submeter real 4 "${REAL_TIME:-02:00:00}" --mem=0 "${dependencia[@]}")
    echo "REAL: job $real_id"
    wrf_id=$(submeter wrf "$nt_wrf" "${WRF_TIME:-10:00:00}" --exclusive --mem=0 --dependency="afterok:$real_id" --kill-on-invalid-dep=yes)
    echo "WRF: job $wrf_id"
    echo "Acompanhar REAL: tail -F '$rodada/logs/real-$real_id/rsl.error.0000'"
    exit 0
fi

[[ $etapa =~ ^(wps|real|wrf)$ && $# == 6 && -n ${SLURM_JOB_ID:-} ]] || falha "Uso: $0 YYYYMMDD_HH horas [--plano]"
rodada=$4
trabalho=$5
module purge
if [[ $etapa == wps ]]; then
    module load mpi
    module load netcdf
else
    module load gnu9/9.4.0 mpich/3.4.2-ucx phdf5/1.10.8 netcdf/4.7.4 netcdf-fortran/4.5.3
fi
ulimit -s unlimited
ulimit -v unlimited
export OMP_STACKSIZE=512M OMP_NUM_THREADS=1 WRF_DEBUG_LEVEL=0
module list
echo "Job $SLURM_JOB_ID | $etapa | $(hostname) | $(date -u) | MPI $(command -v mpirun)"
shopt -s nullglob
verificar_libs() {
    local deps
    deps=$(LC_ALL=C ldd "$1")
    [[ $deps != *"not found"* ]] || falha "Biblioteca ausente em $1: $deps"
}

if [[ $etapa == wps ]]; then
    cd "$trabalho"
    for ((h=0; h<=limite_gfs; h+=6)); do
        arq=$(arquivo_gfs "$h")
        grib_valido "$arq" || falha "GRIB ausente ou inválido no nó de cálculo: $arq"
    done
    # libpng12 usada pelo ungrib da instalação da Egeon.
    if [[ $(LC_ALL=C ldd "$wps/ungrib.exe") == *'not found'* ]]; then
        for dir in "$base/LIBRARIES"/{grib2,usr,libpng-1.2.59,libpng-1.2.50}; do
            [[ -d $dir ]] || continue
            while IFS= read -r -d '' png; do
                caminho="${png%/*}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
                deps=$(LC_ALL=C LD_LIBRARY_PATH="$caminho" ldd "$wps/ungrib.exe")
                if [[ $deps != *'not found'* ]]; then export LD_LIBRARY_PATH="$caminho"; break 2; fi
            done < <(find -L "$dir" -name libpng12.so.0 -type f -print0)
        done
    fi
    for exe in geogrid ungrib metgrid; do verificar_libs "$wps/$exe.exe"; done
    ln -s "$wps/geogrid" geogrid
    ln -s "$wps/metgrid" metgrid
    ln -s "$wps/ungrib/Variable_Tables/Vtable.GFS" Vtable
    cat > namelist.wps <<WPS
&share
 wrf_core='ARW', max_dom=2,
 start_date='$(instante 0)', '$(instante 0)',
 end_date='$(instante "$limite_gfs")', '$(instante "$limite_gfs")',
 interval_seconds=21600, io_form_geogrid=2,
/
&geogrid
 parent_id=1,1, parent_grid_ratio=1,3,
 i_parent_start=1,144, j_parent_start=1,71,
 e_we=403,361, e_sn=286,349, geog_data_res='default','default',
 dx=12000, dy=12000, map_proj='lambert',
 ! Projeção esférica reconstruída pelos cantos visíveis no Domain Wizard.
 ref_lat=-26.5997, ref_lon=-51.5119, stand_lon=-49.8658,
 truelat1=-25.583, truelat2=-25.583,
 geog_data_path='$geog',
/
&ungrib
 out_format='WPS', prefix='FILE',
/
&metgrid
 fg_name='FILE', io_form_metgrid=2,
/
WPS
    "$wps/geogrid.exe"
    for d in d01 d02; do
        exigir "geo_em.$d.nc"
    done
    gribs=()
    for ((h=0; h<=limite_gfs; h+=6)); do gribs+=("$(arquivo_gfs "$h")"); done
    "$wps/link_grib.csh" "${gribs[@]}"
    "$wps/ungrib.exe"
    "$wps/metgrid.exe"
    conferir_wps "$trabalho"
    echo "WPS concluído em $trabalho"
    exit 0
fi

# Gera dois namelists quando o fim do WRF cai entre horários de contorno.
namelist_wrf() {
    local prazo_etapa=$1 fim
    fim=$(instante "$prazo_etapa" %Y%m%d_%H)
    cat <<WRF
&time_control
 run_days=$((prazo_etapa / 24)), run_hours=$((prazo_etapa % 24)), run_minutes=0, run_seconds=0,
 start_year=${ciclo:0:4},${ciclo:0:4}, start_month=${ciclo:4:2},${ciclo:4:2},
 start_day=${ciclo:6:2},${ciclo:6:2}, start_hour=${ciclo:9:2},${ciclo:9:2},
 end_year=${fim:0:4},${fim:0:4}, end_month=${fim:4:2},${fim:4:2},
 end_day=${fim:6:2},${fim:6:2}, end_hour=${fim:9:2},${fim:9:2},
 interval_seconds=21600, input_from_file=.true.,.true.,
 history_interval=60,60, frames_per_outfile=1,1, restart=.false.,
 io_form_history=2, io_form_restart=2, io_form_input=2, io_form_boundary=2, debug_level=0,
/
&domains
 time_step=60, max_dom=2, e_we=403,361, e_sn=286,349, e_vert=41,41, p_top_requested=5000,
 num_metgrid_levels=$niveis, num_metgrid_soil_levels=$solos,
 dx=12000,4000, dy=12000,4000, grid_id=1,2, parent_id=1,1,
 i_parent_start=1,144, j_parent_start=1,71, parent_grid_ratio=1,3, parent_time_step_ratio=1,3,
 feedback=1, smooth_option=0, nproc_x=-1, nproc_y=-1,
/
&physics
 mp_physics=8,8, ra_lw_physics=4,4, ra_sw_physics=4,4, radt=10,10,
 sf_sfclay_physics=1,1, sf_surface_physics=2,2, bl_pbl_physics=1,1, bldt=0,0,
 cu_physics=16,16, cudt=0,0, isfflx=1, ifsnow=0, icloud=1, surface_input_source=1,
 num_soil_layers=4, num_land_cat=$classes, sf_urban_physics=0,0,
/
&fdda
/
&dynamics
 w_damping=0, diff_opt=1,1, km_opt=4,4, diff_6th_opt=0,0, diff_6th_factor=0.12,0.12,
 base_temp=290., damp_opt=0, zdamp=5000.,5000., dampcoef=0.2,0.2,
 khdif=0,0, kvdif=0,0, non_hydrostatic=.true.,.true., moist_adv_opt=1,1, scalar_adv_opt=1,1,
/
&bdy_control
 spec_bdy_width=5, spec_zone=1, relax_zone=4, specified=.true.,.false., nested=.false.,.true.,
/
&grib2
/
&chem
 chem_opt=0,0, aer_ra_feedback=0,
/
&namelist_quilt
 nio_tasks_per_group=0, nio_groups=1,
/
WRF
}
tabelas() {
    local arq
    for arq in "$em_real"/*.TBL "$em_real"/*.tbl "$em_real"/*_DATA* "$em_real"/CAMtr_* \
               "$em_real"/*.formatted "$em_real"/*.dat "$em_real"/*.bin "$em_real"/*.asc "$em_real"/tr49t*; do
        [[ -f $arq ]] || continue
        ln -s "$arq" .
    done
}

inicial=(wrfinput_d01 wrfinput_d02 wrfbdy_d01)
publicar_copias() (
    # O job WRF lê sempre as entradas da própria rodada; a raiz guarda a última publicação.
    exec 9>"$em_real/.publicar_real.lock"
    flock 9
    local backup="$em_real/backup_real/antes-$SLURM_JOB_ID" arq tmp
    tmp=$(mktemp -d "$em_real/.publicar-XXXXXXXX")
    trap 'rm -rf -- "$tmp"' EXIT
    cp -p -- "${inicial[@]}" "$tmp/"
    for arq in "${inicial[@]}"; do
        if [[ -e $em_real/$arq || -L $em_real/$arq ]]; then
            mkdir -p "$backup"
            if [[ -f $em_real/$arq ]]; then cp -pL "$em_real/$arq" "$backup/$arq"
            elif [[ -L $em_real/$arq ]]; then cp -P "$em_real/$arq" "$backup/$arq"
            else falha "Destino inesperado: $em_real/$arq"; fi
        fi
    done
    for arq in "${inicial[@]}"; do mv -fT -- "$tmp/$arq" "$em_real/$arq"; done
)
if [[ $etapa == real ]]; then
    conferir_wps "$trabalho"
    logreal="$rodada/logs/real-$SLURM_JOB_ID"
    mkdir "$logreal"
    cd "$logreal"
    tabelas
    ln -s "$trabalho"/met_em.d0[12].*.nc .
    # Apenas o REAL consulta o NetCDF, já no ambiente GNU/MPICH.
    # A ausência do utilitário (127) permite usar os parâmetros do teste GFS/MODIS.
    if ncdump -h "met_em.d01.$(instante 0).nc" > met_em.header 2> ncdump.log; then
        niveis=$(awk '$1=="num_metgrid_levels" && $2=="=" {print int($3)}' met_em.header)
        solos=$(awk 'toupper($1)==":NUM_METGRID_SOIL_LEVELS" {print int($3)}' met_em.header)
        for d in d01 d02; do
            ncdump -h "$trabalho/geo_em.$d.nc" > "geo_em.$d.header"
            grep -Ei ':(corner_lats|corner_lons)' "geo_em.$d.header" || true
        done
        classes=$(awk 'toupper($1)==":NUM_LAND_CAT" {print int($3)}' geo_em.d01.header)
        [[ $niveis =~ ^[1-9][0-9]*$ && $solos =~ ^[1-9][0-9]*$ && $classes =~ ^[1-9][0-9]*$ ]] || falha "Confira níveis e categorias nos cabeçalhos met_em e geo_em."
    else
        codigo=$?
        cat ncdump.log >&2
        [[ $codigo == 127 ]] || falha "Falha na leitura do met_em pelo ncdump (código $codigo)."
        echo "Aviso: ncdump indisponível. Assumindo a configuração GFS/MODIS do teste." >&2
        niveis=34
        solos=4
        classes=21
    fi
    echo "REAL: num_metgrid_levels=$niveis, num_metgrid_soil_levels=$solos, num_land_cat=$classes"
    namelist_wrf "$limite_gfs" > namelist.input
    verificar_libs "$em_real/real.exe"
    mpirun -np "$SLURM_NTASKS" "$em_real/real.exe"
    grep -EH 'SUCCESS (COMPLETE )?(REAL_EM|EM_REAL) INIT' rsl.*.0000
    for arq in "${inicial[@]}"; do exigir "$arq"; done
    mv -- "${inicial[@]}" "$rodada/"
    cd "$rodada"
    namelist_wrf "$horas" > namelist.input
    publicar_copias
    echo "REAL concluído. Entradas em $rodada"
    exit 0
fi

cd "$rodada"
for arq in "${inicial[@]}" namelist.input; do exigir "$arq"; done
tabelas
verificar_libs "$em_real/wrf.exe"
mpirun -np "$SLURM_NTASKS" "$em_real/wrf.exe"
conferir_previsao "$rodada"
echo "WRF concluído. $((horas+1)) saídas horárias por domínio em $rodada"
