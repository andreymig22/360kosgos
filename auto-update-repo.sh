#!/bin/bash
# =============================================================================
# auto-update-repo.sh
#
# Автообновление репозитория2 ("360", https://git.kosgos.ru/y_silenok/360.git)
# из релизов движка vn-vertical-engine (репозиторий1,
# https://github.com/IlyaBarilo/vn-vertical-engine.git).
#
# Что делает скрипт:
#   0. Получает свежие коммиты из удалённого репозитория (origin, репозиторий2),
#      чтобы локальная копия не отставала до замены файлов релизом.
#   1. Определяет последний релиз IlyaBarilo/vn-vertical-engine, в котором есть архив
#      vn-vertical-engine-latest-update.zip (если последний релиз без ассета —
#      берётся предыдущий релиз с ассетом).
#   2. Скачивает из релиза архив vn-vertical-engine-latest-update.zip.
#   3. Распаковывает архив прямо в каталог, где лежит скрипт (это и есть
#      репозиторий2), перезаписывая (заменяя) все файлы.
#   4. Коммитит изменения и отправляет коммит (push) в origin (репозиторий2).
#
# Скрипт должен лежать в корне репозитория2 и запускаться из этого каталога.
#
# Требования на VPS (Ubuntu): git, curl, unzip
#   sudo apt-get update && sudo apt-get install -y git curl unzip
#
# Root-права НЕ требуются: скрипт должен запускаться от имени пользователя,
# которому принадлежит репозиторий2 (файлы каталога должны быть доступны ему
# на запись). Лог по умолчанию пишется в "$REPO_PATH/local/logs/"
# (переопределяется переменной LOG_FILE), блокировка — в "${TMPDIR:-/tmp}"
# (переопределяется переменной LOCK_FILE).
#
# Установка на VPS:
#   - положить скрипт в корень репозитория2;
#   - сделать исполняемым:    chmod +x auto-update-repo.sh;
#   - настроить права на push для origin: скопировать шаблон
#     auto-update-credentials.example в auto-update-credentials и вписать
#     логин/пароль (ИЛИ передать GIT_PUSH_USERNAME / GIT_PUSH_PASSWORD, см. ниже);
#   - добавить в cron от имени этого пользователя, например:
#       0 3 * * * cd /var/www/html && /bin/bash auto-update-repo.sh \
#                              >> /var/www/html/local/logs/auto-update-repo.cron.log 2>&1
# =============================================================================

set -u   # выходить при обращении к неопределённым переменным

# -----------------------------------------------------------------------------
# Каталог репозитория2 = каталог, в котором лежит этот скрипт.
# Определяем его до остальной конфигурации: пути лога и блокировки по
# умолчанию строятся от этого каталога, чтобы скрипт не требовал root-прав.
# -----------------------------------------------------------------------------
REPO_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# -----------------------------------------------------------------------------
# Конфигурация
# -----------------------------------------------------------------------------
UPSTREAM_OWNER="IlyaBarilo"                            # владелец репозитория1
UPSTREAM_REPO="vn-vertical-engine"                     # имя репозитория1
RELEASE_ASSET="vn-vertical-engine-latest-update.zip"   # файл из релиза, который скачиваем
RELEASE_TAG_OVERRIDE=""   # чтобы зафиксировать конкретный тег, впишите, напр. "v0.6.4"; пусто = всегда последний

CURRENT_RELEASE_FILE=".current_release"  # маркер применённого релиза (хранится в git репозитория2)
CREDENTIALS_FILE="auto-update-credentials"  # файл с логином/паролем для push (в .gitignore; шаблон auto-update-credentials.example)

GIT_REMOTE="origin"                    # remote репозитория2, в который делаем push
COMMIT_MESSAGE_PREFIX="[auto-update]"  # префикс сообщения коммита

# Пути по умолчанию не требуют root: лог пишется в локальный каталог
# репозитория (local/ игнорируется git), блокировка — в системный tmp.
# При необходимости пути можно переопределить переменными LOG_FILE/LOCK_FILE.
LOG_FILE="${LOG_FILE:-$REPO_PATH/local/logs/auto-update-repo.log}"
LOCK_FILE="${LOCK_FILE:-${TMPDIR:-/tmp}/auto-update-repo.lock}"
MAX_LOG_SIZE=10485760                              # ротация лога при превышении 10 MB

# Учётные данные для push по HTTPS (опционально). Если remote origin уже
# настроен с учётными данными (например, https://user:token@host/repo.git),
# переменные не нужны.
#
# Логин и пароль можно задать:
#   1) в файле "$CREDENTIALS_FILE" рядом со скриптом (строки ИМЯ=значение).
#      Скопируйте шаблон и впишите свои данные:
#          cp auto-update-credentials.example auto-update-credentials
#      Файл "$CREDENTIALS_FILE" добавлен в .gitignore и не попадёт в git.
#   2) переменными окружения:
#          GIT_PUSH_USERNAME=<логин> GIT_PUSH_PASSWORD=<пароль> ./auto-update-repo.sh
GIT_PUSH_USERNAME="${GIT_PUSH_USERNAME:-}"
GIT_PUSH_TOKEN="${GIT_PUSH_TOKEN:-}"
GIT_PUSH_PASSWORD="${GIT_PUSH_PASSWORD:-}"

# -----------------------------------------------------------------------------
# Вспомогательные функции
# -----------------------------------------------------------------------------
log_message() {
    local msg
    msg="$(date '+%Y-%m-%d %H:%M:%S') - $*"
    echo "$msg"
    # Каталог лога может отсутствовать (например, local/logs) — создаём его
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    if touch "$LOG_FILE" 2>/dev/null; then
        echo "$msg" >> "$LOG_FILE"
    fi
}

cleanup_log() {
    [ -f "$LOG_FILE" ] || return 0
    local size
    size="$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)"
    if [ "${size:-0}" -gt "$MAX_LOG_SIZE" ]; then
        mv "$LOG_FILE" "$LOG_FILE.old" 2>/dev/null
        touch "$LOG_FILE" 2>/dev/null
        log_message "Лог-файл ротирован ($size байт)"
    fi
}

LOCK_OWNER=0
acquire_lock() {
    mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
    local pid
    # Атомарный захват блокировки через noclobber
    if ! ( set -C; : > "$LOCK_FILE" ) 2>/dev/null; then
        pid="$(cat "$LOCK_FILE" 2>/dev/null || echo '')"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            log_message "Другой экземпляр скрипта уже работает (PID=$pid). Выход."
            exit 1
        fi
        # Lock-файл остался от давно завершённого процесса — удаляем и пробуем снова
        log_message "Обнаружен устаревший lock-файл (PID=$pid), удаляю и продолжаю"
        rm -f "$LOCK_FILE"
        ( set -C; : > "$LOCK_FILE" ) 2>/dev/null || true
    fi
    LOCK_OWNER=1
    echo $$ > "$LOCK_FILE"
    log_message "Блокировка захвачена (PID=$$)"
}

release_lock() {
    if [ "$LOCK_OWNER" = "1" ]; then
        rm -f "$LOCK_FILE" 2>/dev/null || true
        LOCK_OWNER=0
    fi
}
trap release_lock EXIT   # блокировка снимается при любом завершении

# Распаковка zip: предпочитаем unzip, запасной вариант — python3
extract_zip() {
    local zip_file="$1" dest="$2"
    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$zip_file" -d "$dest"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip_file" "$dest"
    else
        log_message "ОШИБКА: не установлен unzip (и нет запасного python3). Установите: sudo apt install -y unzip"
        return 1
    fi
}

# Выбор тега релиза для применения: последний релиз, у которого ЕСТЬ ассет RELEASE_ASSET.

# Если самый свежий релиз опубликован без ассета (как v0.6.5), берём предыдущий релиз с ассетом.

get_best_release_tag() {
    if [ -n "$RELEASE_TAG_OVERRIDE" ]; then
        echo "$RELEASE_TAG_OVERRIDE"
        return 0
    fi

    # Основной путь: GitHub API — список релизов (новые первыми) с составом ассетов.
    # Один запрос за запуск (без токена лимит 60 запросов/час; для cron раз в день/час хватает).
    if command -v python3 >/dev/null 2>&1; then
        local json tag
        json="$(curl -fsSL --max-time 60 \
            -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases?per_page=50" \
            2>/dev/null)"
        if [ -n "$json" ]; then
            tag="$(printf '%s' "$json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
asset = sys.argv[1]
for rel in data:
    for a in (rel.get("assets") or []):
        if a.get("name") == asset:
            print(rel["tag_name"])
            sys.exit(0)
sys.exit(1)
' "$RELEASE_ASSET" 2>/dev/null)"
            if [ -n "$tag" ]; then
                echo "$tag"
                return 0
            fi
            # Ассет RELEASE_ASSET не найден ни в одном из последних 50 релизов
            return 2
        fi
        # GitHub API недоступен (лимит запросов?) — переходим к запасному способу
        :
    fi

    # Запасной путь: последний релиз через HTTP-редирект (обход лимитов API).
    # GitHub перенаправляет /releases/latest на /releases/tag/<TAG>.
    # Примечание: если у последнего релиза нет ассета — скачивание ниже вернёт 404.


    local url
    url="$(curl -sL --max-time 60 -o /dev/null -w '%{url_effective}' \
        "https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases/latest" 2>/dev/null)"
    url="${url%/}"
    case "$url" in
        */releases/tag/*) echo "${url##*/releases/tag/}" ;;
        *)                 echo "" ;;
    esac
}

# -----------------------------------------------------------------------------
# Шаг 0: получить коммиты из удалённого репозитория (origin) перед заменой файлов
# -----------------------------------------------------------------------------
# Загружает логин/пароль из файла $CREDENTIALS_FILE (если он есть). Файл
# игнорируется git и не попадает в репозиторий. Формат строк: ИМЯ=значение.
load_credentials() {
    local cred_file line key val
    cred_file="$REPO_PATH/$CREDENTIALS_FILE"
    if [ ! -f "$cred_file" ]; then
        log_message "Файл '$CREDENTIALS_FILE' не найден — использую переменные окружения GIT_PUSH_USERNAME / GIT_PUSH_PASSWORD"
        return 0
    fi
    log_message "Загружаю учётные данные из '$CREDENTIALS_FILE'"
    while IFS= read -r line || [ -n "$line" ]; do
        # Пропускаем пустые строки и комментарии
        case "$line" in
            ''|\#*) continue ;;
        esac
        key="${line%%=*}"
        val="${line#*=}"
        [ "$key" = "$line" ] && continue  # нет '=' — пропускаем
        # Убираем пробелы по краям
        key="$(printf '%s' "$key" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        # Снимаем парные кавычки, если есть
        case "$val" in
            \"*\") val="${val#\"}"; val="${val%\"}" ;;
            \'*\') val="${val#\'}"; val="${val%\'}" ;;
        esac
        case "$key" in
            GIT_PUSH_USERNAME) GIT_PUSH_USERNAME="$val" ;;
            GIT_PUSH_PASSWORD) GIT_PUSH_PASSWORD="$val" ;;
            GIT_PUSH_TOKEN)    GIT_PUSH_TOKEN="$val" ;;
        esac
    done < "$cred_file"
}

# Подставляет учётные данные в URL remote для fetch/pull/push.
apply_remote_credentials() {
    local cur cred
    cred="${GIT_PUSH_TOKEN:-${GIT_PUSH_PASSWORD:-}}"
    if [ -n "$cred" ]; then
        cur="$(git remote get-url "$GIT_REMOTE" 2>/dev/null || true)"
        case "$cur" in
            https://*@*) : ;; # учётные данные уже есть в URL remote
            https://*)
                git remote set-url "$GIT_REMOTE" \
                    "https://${GIT_PUSH_USERNAME:-token}:${cred}@${cur#https://}" \
                    && log_message "В remote $GIT_REMOTE подставлены учётные данные"
                ;;
        esac
    fi
}

# Получает коммиты из удалённого репозитория, чтобы локальная копия не отставала
# от origin: иначе релиз (cp -a) перезапишет файлы, а последующий push не пройдёт
# из-за расхождения веток. Fast-forward обновляет ветку без ручного merge.
sync_with_remote() {
    local branch
    cd "$REPO_PATH" || { log_message "ОШИБКА: не могу перейти в $REPO_PATH"; return 1; }

    apply_remote_credentials

    branch="$(git rev-parse --abbrev-ref HEAD)"
    log_message "Шаг 0.1: получаю коммиты из $GIT_REMOTE/$branch ..."
    if ! git pull --ff-only "$GIT_REMOTE" "$branch"; then
        log_message "ОШИБКА: не удалось получить коммиты из $GIT_REMOTE/$branch (проверьте доступ/учётные данные, незакоммиченные файлы)"
        return 1
    fi
    log_message "Шаг 0 выполнен: локальная копия синхронизирована с $GIT_REMOTE/$branch"
    return 0
}

# -----------------------------------------------------------------------------
# Шаг 1: скачать релизный архив и развернуть его поверх репозитория2
# -----------------------------------------------------------------------------
deploy_release() {
    local tag="$1"
    local asset_url tmp zip_file extract_dir src_dir subdirs files_root

    asset_url="https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases/download/${tag}/${RELEASE_ASSET}"
    tmp="$(mktemp -d)" || { log_message "ОШИБКА: не удалось создать временный каталог"; return 1; }
    zip_file="$tmp/update.zip"
    extract_dir="$tmp/extracted"
    mkdir -p "$extract_dir"

    log_message "Шаг 1.1: скачиваю релиз $tag: $asset_url"
    if ! curl -fsSL --retry 3 --retry-delay 5 --max-time 900 -o "$zip_file" "$asset_url"; then
        log_message "ОШИБКА: не удалось скачать $RELEASE_ASSET для релиза $tag (404 = ассет не загружен в этот релиз; при следующем запуске скрипт выберет предыдущий релиз с ассетом)"
        rm -rf "$tmp"
        return 1
    fi

    log_message "Шаг 1.2: распаковываю архив"
    if ! extract_zip "$zip_file" "$extract_dir"; then
        log_message "ОШИБКА: не удалось распаковать $RELEASE_ASSET"
        rm -rf "$tmp"
        return 1
    fi

    # Если архив содержит ровно один каталог верхнего уровня — берём его как корень пакета
    src_dir="$extract_dir"
    subdirs="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type d | wc -l)"
    files_root="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type f | wc -l)"
    if [ "$subdirs" -eq 1 ] && [ "$files_root" -eq 0 ]; then
        src_dir="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type d)"
    fi

    # Страховка: никогда не перезаписываем служебный каталог git репозитория2
    rm -rf "$src_dir/.git"

    log_message "Шаг 1.3: копирую файлы в $REPO_PATH (замена всех файлов)"
    if ! cp -a "$src_dir"/. "$REPO_PATH"/; then
        log_message "ОШИБКА: не удалось скопировать файлы в $REPO_PATH"
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
    log_message "Шаг 1 выполнен: файлы релиза $tag развёрнуты"
    return 0
}

# -----------------------------------------------------------------------------
# Шаг 2: закоммитить изменения и отправить их в origin (репозиторий2)
# -----------------------------------------------------------------------------
commit_and_push() {
    local tag="$1" branch
    cd "$REPO_PATH" || { log_message "ОШИБКА: не могу перейти в $REPO_PATH"; return 1; }

    # Для коммитов на свежем сервере нужен identity git
    git config user.name  >/dev/null 2>&1 || git config user.name  "auto-update-bot"
    git config user.email >/dev/null 2>&1 || git config user.email "auto-update@localhost"

    # Опционально: подставляем учётные данные из переменных окружения в URL remote
    apply_remote_credentials

    # Фиксируем применённый релиз (маркер хранится в git, поэтому на новом
    # сервере скрипт сразу поймёт, какой релиз уже развёрнут)
    echo "$tag" > "$REPO_PATH/$CURRENT_RELEASE_FILE"

    git add -A
    if git diff --cached --quiet; then
        log_message "Изменений для коммита нет (релиз $tag уже был применён)"
        return 0
    fi

    if ! git commit -m "$COMMIT_MESSAGE_PREFIX update vn-vertical-engine to $tag"; then
        log_message "ОШИБКА: не удалось создать коммит (проверьте user.name/user.email и права в $REPO_PATH)"
        return 1
    fi
    log_message "Создан коммит: $(git rev-parse --short HEAD)"

    branch="$(git rev-parse --abbrev-ref HEAD)"
    log_message "Шаг 2: отправляю коммит в $GIT_REMOTE/$branch ..."
    if git push "$GIT_REMOTE" "HEAD:$branch"; then
        log_message "Push выполнен успешно"
        return 0
    fi
    log_message "ОШИБКА: не удалось отправить коммит в $GIT_REMOTE/$branch (проверьте учётные данные/доступ)"
    return 1
}

# -----------------------------------------------------------------------------
# Основной сценарий
# -----------------------------------------------------------------------------
main() {
    acquire_lock
    log_message "========== Запуск автообновления репозитория =========="
    cleanup_log

    # Загружаем логин/пароль из файла auto-update-credentials (если он есть)
    load_credentials

    # Предварительные проверки окружения
    if ! command -v curl >/dev/null 2>&1; then
        log_message "ОШИБКА: не установлен curl. Установите: sudo apt install -y curl"
        exit 1
    fi
    if [ ! -d "$REPO_PATH/.git" ]; then
        log_message "ОШИБКА: $REPO_PATH не является git-репозиторием (.git не найден)"
        exit 1
    fi
    if ! git -C "$REPO_PATH" remote get-url "$GIT_REMOTE" >/dev/null 2>&1; then
        log_message "ОШИБКА: remote '$GIT_REMOTE' отсутствует в репозитории $REPO_PATH"
        exit 1
    fi

    # Определяем подходящий релиз: последний, у которого есть ассет RELEASE_ASSET.

    # Если последний релиз опубликован без ассета (например v0.6.5) — берётся
    # предыдущий релиз с ассетом (скрипт сам подхватит новый, когда автор его зальёт).
    local latest current check_rc
    latest="$(get_best_release_tag)"
    check_rc=$?
    if [ "$check_rc" -eq 2 ]; then
        log_message "В релизах ${UPSTREAM_OWNER}/${UPSTREAM_REPO} не найден ассет $RELEASE_ASSET"
        exit 1
    fi
    if [ -z "$latest" ]; then
        log_message "ОШИБКА: не удалось определить подходящий релиз (нет соединения с github.com?)"
        exit 1
    fi
    log_message "Применяемый релиз ${UPSTREAM_OWNER}/${UPSTREAM_REPO}: $latest"

    current=""
    if [ -f "$REPO_PATH/$CURRENT_RELEASE_FILE" ]; then
        current="$(cat "$REPO_PATH/$CURRENT_RELEASE_FILE")"
    fi

    if [ "$current" = "$latest" ]; then
        log_message "Новых релизов нет (уже применён: $current)"
        log_message "========== Автообновление завершено =========="
        exit 0
    fi
    log_message "Найден новый релиз: $latest (применённый: ${current:-нет})"

    # Шаг 0: сначала получаем коммиты из удалённого репозитория, чтобы релиз не
    # перезаписал изменения, пришедшие в origin с других машин
    if ! sync_with_remote; then
        log_message "ОШИБКА: шаг 0 (получение коммитов из $GIT_REMOTE) не выполнен. Замена файлов отменена."
        exit 1
    fi

    # Шаг 1: скачать и развернуть архив поверх репозитория2
    if ! deploy_release "$latest"; then
        log_message "ОШИБКА: шаг 1 (развёртывание релиза) не выполнен. Push пропущен."
        exit 1
    fi

    # Шаг 2: коммит + push в origin (репозиторий2)
    if ! commit_and_push "$latest"; then
        log_message "ОШИБКА: шаг 2 (коммит/push) не выполнен. Файлы уже заменены на диске."
        exit 1
    fi

    log_message "Релиз $latest развёрнут, закоммичен и отправлен в $GIT_REMOTE"
    log_message "========== Автообновление завершено =========="
    exit 0
}

main "$@"