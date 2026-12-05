
#!/bin/bash

set -Eeuo pipefail

# ==================================================
# REMNAWAVE NODE PREPARATION
# Ubuntu 24.04 LTS
# ==================================================

# ---------- COLORS ----------

RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;36m'
MAGENTA='\033[1;35m'
WHITE='\033[1;37m'
RESET='\033[0m'

LOG="/var/log/remnawave-prepare.log"
CONFIG="/etc/sysctl.d/99-remnawave.conf"

CURRENT_STEP="Инициализация"
DEFAULT_IFACE=""
FIREWALL_ENABLED="NO"
FIREWALL_STATUS="DISABLED"

SCANNER_ENABLED="NO"
SCANNER_STATUS="SKIPPED"
SCANNER_CIDR=""
SCANNER_IPV4=""
SCANNER_DIR="/opt/realitlscanner"
SCANNER_BINARY="/usr/local/bin/RealiTLScanner"
SCANNER_CSV="/opt/realitlscanner/results.csv"
SCANNER_LOG="/var/log/realitlscanner.log"
SCANNER_REPORT="/var/log/realitlscanner-report.txt"

# ---------- OUTPUT ----------

success() {
    printf "${GREEN}[  OK  ]${RESET} %s\n" "$1"
}

error() {
    printf "${RED}[ ERROR ]${RESET} %s\n" "$1"
}

info() {
    printf "${BLUE}[ INFO ]${RESET} %s\n" "$1"
}

step() {
    echo ""
    printf "${MAGENTA}==========================================${RESET}\n"
    printf "${WHITE} %s${RESET}\n" "$1"
    printf "${MAGENTA}==========================================${RESET}\n"
}

# ---------- ERROR HANDLER ----------

handle_error() {
    local rc=$?

    error "Этап: ${CURRENT_STEP}"
    error "Код ошибки: ${rc}"
    error "Строка скрипта: ${BASH_LINENO[0]:-неизвестна}"
    error "Подробности: ${LOG}"

    exit "$rc"
}

trap handle_error ERR

# ---------- INTERACTIVE INPUT ----------

ask() {
    local prompt="$1"
    local answer

    if [[ ! -r /dev/tty ]]; then
        error "Не найден терминал для ввода ответов."
        error "Запустите скрипт из интерактивного SSH-терминала."
        exit 1
    fi

    printf "${YELLOW}%s${RESET}" "$prompt" > /dev/tty

    IFS= read -r answer < /dev/tty || {
        error "Не удалось получить ответ."
        exit 1
    }

    REPLY="$answer"
}

# ---------- ROOT CHECK ----------

if [[ $EUID -ne 0 ]]; then
    error "Запустите скрипт от root."
    echo "Используйте: curl ... | sudo bash"
    exit 1
fi

# ---------- LOGGING ----------

touch "$LOG"
exec > >(tee -a "$LOG") 2>&1

# ---------- HEADER ----------

if [[ -t 1 && -n "${TERM:-}" ]]; then
    clear 2>/dev/null || true
fi

echo ""
printf "${MAGENTA}"
echo "=============================================="
echo "                                              "
echo "       REMNAWAVE NODE PREPARATION             "
echo "                                              "
echo "              UBUNTU 24.04                    "
echo "                                              "
echo "=============================================="
printf "${RESET}"

# ---------- OS CHECK ----------

CURRENT_STEP="Проверка операционной системы"

step "[ 0/5 ] ПРОВЕРКА СИСТЕМЫ"

if [[ ! -f /etc/os-release ]]; then
    error "Не найден файл /etc/os-release."
    exit 1
fi

source /etc/os-release

if [[ "$ID" != "ubuntu" || "$VERSION_ID" != "24.04" ]]; then
    error "Требуется Ubuntu 24.04. Обнаружено: ${PRETTY_NAME}"
    exit 1
fi

success "Обнаружена ${PRETTY_NAME}"

# ---------- FIREWALL QUESTION ----------

CURRENT_STEP="Выбор настройки Firewall"

echo ""
step "НАСТРОЙКА FIREWALL (UFW)"

echo ""
info "Firewall защищает сервер от нежелательных входящих соединений."
echo ""
info "При включении будут разрешены следующие порты:"
echo ""

printf "${GREEN}  22/tcp  - SSH${RESET}\n"
printf "${GREEN}  443/tcp - HTTPS${RESET}\n"

echo ""
info "Дополнительные порты можно будет указать отдельно."
echo ""
info "Если Firewall не нужен, нажмите Enter."
echo ""

ask "Включить Firewall? [y/N]: "

case "$REPLY" in
    y|Y|yes|YES|д|Д|да|ДА)
        FIREWALL_ENABLED="YES"
        success "Firewall выбран для установки и настройки."
        ;;
    *)
        FIREWALL_ENABLED="NO"
        info "Настройка Firewall пропущена."
        ;;
esac

# ---------- TLSREALITYSCANNER QUESTION ----------

CURRENT_STEP="Выбор TLSRealityScanner"

echo ""
step "ДОПОЛНИТЕЛЬНОЕ СКАНИРОВАНИЕ TLSREALITYSCANNER"

echo ""
info "Доступна дополнительная проверка TLSRealityScanner."
info "Программа обнаруживает TLS-серверы и извлекает"
info "домены из их сертификатов."
echo ""

info "Сканирование будет проводиться по полному CIDR"
info "основного IPv4-интерфейса сервера."
echo ""

info "Продолжительность сканирования: 180 секунд."
info "Программа будет работать в фоновом режиме."
echo ""

info "Официальный репозиторий:"
info "https://github.com/XTLS/RealiTLScanner"
echo ""

ask "Запустить TLSRealityScanner? [y/N]: "

case "$REPLY" in
    y|Y|yes|YES|д|Д|да|ДА)
        SCANNER_ENABLED="YES"
        success "TLSRealityScanner выбран."
        ;;
    *)
        SCANNER_ENABLED="NO"
        SCANNER_STATUS="SKIPPED"
        info "Сканирование пропущено."
        ;;
esac

echo ""
success "Проверка системы завершена."

# ---------- NONINTERACTIVE ----------

export DEBIAN_FRONTEND=noninteractive

# ---------- STEP 1 ----------

CURRENT_STEP="Обновление системы"

step "[ 1/5 ] ОБНОВЛЕНИЕ СИСТЕМЫ"

info "Обновление списка пакетов..."

apt-get update

success "Список пакетов обновлён."

info "Установка системных обновлений..."

apt-get \
    -o Dpkg::Options::="--force-confdef" \
    -o Dpkg::Options::="--force-confold" \
    upgrade -y

success "Системные пакеты обновлены."

info "Установка необходимых утилит..."

PACKAGES=(
    curl
    wget
    nano
    sudo
    ca-certificates
    gnupg
    lsb-release
    iproute2
    net-tools
)

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then
    PACKAGES+=(ufw)
fi

if [[ "$SCANNER_ENABLED" == "YES" ]]; then
    PACKAGES+=(
        git
        golang-go
        python3
    )
fi

apt-get install -y "${PACKAGES[@]}"

for package in curl wget nano sudo iproute2; do
    if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
        grep -q "install ok installed"; then

        error "Пакет $package не установлен."
        exit 1
    fi
done

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then
    if ! dpkg-query -W -f='${Status}' ufw 2>/dev/null |
        grep -q "install ok installed"; then

        error "Не удалось установить UFW."
        exit 1
    fi

    success "UFW установлен."
fi

if [[ "$SCANNER_ENABLED" == "YES" ]]; then

    for package in git golang-go python3; do
        if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
            grep -q "install ok installed"; then

            error "Не удалось установить $package."
            exit 1
        fi
    done

    success "Git, Go и Python установлены."
fi

success "Необходимые пакеты установлены."
success "ЭТАП 1 ЗАВЕРШЁН."

# ---------- STEP 2 ----------

CURRENT_STEP="Включение TCP BBR и FQ"

step "[ 2/5 ] ВКЛЮЧЕНИЕ TCP BBR"

info "Проверка поддержки BBR ядром..."

if ! grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
    error "Текущее ядро не поддерживает BBR."
    exit 1
fi

info "Создание конфигурации sysctl..."

cat > "$CONFIG" <<'EOF'
# Remnawave server configuration

# TCP BBR
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# Disable ICMP Echo Requests
net.ipv4.icmp_echo_ignore_all = 1

# Disable IPv6
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF

info "Применение настроек..."

sysctl --system

if [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" != "bbr" ]]; then
    error "Не удалось активировать BBR."
    exit 1
fi

success "TCP BBR успешно включён."

if [[ "$(sysctl -n net.core.default_qdisc)" != "fq" ]]; then
    error "Не удалось установить FQ по умолчанию."
    exit 1
fi

success "FQ установлен по умолчанию."

DEFAULT_IFACE=$(ip -4 route show default | awk 'NR==1 {print $5}')

if [[ -z "$DEFAULT_IFACE" ]]; then
    error "Не найден интерфейс с маршрутом IPv4 по умолчанию."
    exit 1
fi

info "Основной интерфейс: $DEFAULT_IFACE"

tc qdisc replace dev "$DEFAULT_IFACE" root fq

if ! tc qdisc show dev "$DEFAULT_IFACE" | grep -qE '^qdisc fq '; then
    error "FQ не применился к интерфейсу $DEFAULT_IFACE."
    exit 1
fi

success "FQ активирован на интерфейсе $DEFAULT_IFACE."
success "ЭТАП 2 ЗАВЕРШЁН."

# ---------- STEP 3 ----------

CURRENT_STEP="Отключение ICMP Ping"

step "[ 3/5 ] ОТКЛЮЧЕНИЕ ICMP PING"

if [[ "$(sysctl -n net.ipv4.icmp_echo_ignore_all)" != "1" ]]; then
    error "Не удалось отключить ICMP Echo Requests."
    exit 1
fi

success "ICMP Echo Requests отключены."
success "ЭТАП 3 ЗАВЕРШЁН."

# ---------- STEP 4 ----------

CURRENT_STEP="Отключение IPv6"

step "[ 4/5 ] ОТКЛЮЧЕНИЕ IPv6"

for parameter in \
    net.ipv6.conf.all.disable_ipv6 \
    net.ipv6.conf.default.disable_ipv6 \
    net.ipv6.conf.lo.disable_ipv6
do
    value=$(sysctl -n "$parameter")

    if [[ "$value" != "1" ]]; then
        error "Не удалось отключить IPv6: $parameter (значение: $value)."
        exit 1
    fi

    success "$parameter = $value"
done

success "IPv6 успешно отключён."
success "ЭТАП 4 ЗАВЕРШЁН."

# ---------- STEP 5: FIREWALL ----------

CURRENT_STEP="Настройка Firewall"

step "[ 5/5 ] НАСТРОЙКА FIREWALL"

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then

    info "Настройка правил UFW..."

    # Сохранение SSH-порта, если он известен из SSH-сессии

    SSH_PORT=""

    if [[ -n "${SSH_CONNECTION:-}" ]]; then
        SSH_PORT="${SSH_CONNECTION##* }"
    fi

    # Если SSH_CONNECTION недоступна,
    # определяем порты, на которых слушает sshd.

    if [[ -z "$SSH_PORT" ]]; then

        while read -r state recv send local_addr peer process; do

            if [[ "${process:-}" == *sshd* ]]; then

                candidate="${local_addr##*:}"

                if [[ "$candidate" =~ ^[0-9]+$ ]]; then
                    SSH_PORT="$candidate"
                    break
                fi

            fi

        done < <(ss -lntpH 2>/dev/null || true)

    fi

    ufw default deny incoming
    ufw default allow outgoing

    info "Открытие стандартных портов..."

    ufw allow 22/tcp comment 'SSH'
    ufw allow 443/tcp comment 'HTTPS'

    if [[ -n "$SSH_PORT" && "$SSH_PORT" != "22" ]]; then

        if [[ "$SSH_PORT" =~ ^[0-9]+$ ]] &&
            (( SSH_PORT >= 1 && SSH_PORT <= 65535 )); then

            ufw allow "${SSH_PORT}/tcp" comment 'Current SSH port'

            success "Дополнительно разрешён текущий SSH-порт: $SSH_PORT/tcp"

        fi

    fi

    success "Разрешены 22/tcp и 443/tcp."

    # ---------- EXTRA PORTS INPUT ----------

    echo ""

    info "Теперь можно добавить собственные порты."

    echo ""
    printf "${WHITE}Формат ввода (через запятую):${RESET}\n"
    echo ""

    echo "  80"
    echo "  8080/tcp"
    echo "  8443/tcp"
    echo "  10000:10100/udp"

    echo ""
    echo "Пример:"
    echo "  80, 8080/tcp, 8443/tcp, 10000:10100/udp"
    echo ""

    info "Если дополнительные порты не нужны, просто нажмите Enter."

    echo ""

    while true; do

        ask "Дополнительные порты: "

        PORT_INPUT="$REPLY"

        if [[ -z "$PORT_INPUT" ]]; then
            success "Дополнительные порты не добавлены."
            break
        fi

        IFS=',' read -r -a PORT_ITEMS <<< "$PORT_INPUT"

        VALIDATION_ERROR=""

        for item in "${PORT_ITEMS[@]}"; do

            item="${item//[[:space:]]/}"

            if [[ ! "$item" =~ ^([0-9]{1,5})(:([0-9]{1,5}))?(/(tcp|udp))?$ ]]; then
                VALIDATION_ERROR="Неверный формат: $item"
                break
            fi

            START_PORT="${BASH_REMATCH[1]}"
            END_PORT="${BASH_REMATCH[3]:-}"
            PROTOCOL="${BASH_REMATCH[5]:-tcp}"

            if (( START_PORT < 1 || START_PORT > 65535 )); then
                VALIDATION_ERROR="Недопустимый порт: $START_PORT"
                break
            fi

            if [[ -n "$END_PORT" ]]; then

                if (( END_PORT < 1 || END_PORT > 65535 || END_PORT < START_PORT )); then
                    VALIDATION_ERROR="Неверный диапазон: $START_PORT:$END_PORT"
                    break
                fi

                if [[ "$item" != */tcp && "$item" != */udp ]]; then
                    VALIDATION_ERROR="Для диапазона обязательно укажите /tcp или /udp: $item"
                    break
                fi

            fi

        done

        if [[ -n "$VALIDATION_ERROR" ]]; then

            error "$VALIDATION_ERROR"

            info "Попробуйте ещё раз. Пример: 80, 8080/tcp, 10000:10100/udp"

            continue

        fi

        for item in "${PORT_ITEMS[@]}"; do

            item="${item//[[:space:]]/}"

            if [[ "$item" == */* ]]; then
                ufw allow "$item"
            else
                ufw allow "${item}/tcp"
            fi

            success "Добавлено правило: $item"

        done

        break

    done

    # ---------- ENABLE FIREWALL ----------

    info "Включение UFW..."

    ufw --force enable

    if ! ufw status | grep -q "Status: active"; then
        error "UFW не удалось активировать."
        exit 1
    fi

    FIREWALL_STATUS="ACTIVE"

    success "Firewall успешно активирован."

else

    FIREWALL_STATUS="DISABLED"

    info "Firewall пропущен по выбору пользователя."

fi

success "ЭТАП 5 ЗАВЕРШЁН."

# ==================================================
# OPTIONAL STEP 6: TLSREALITYSCANNER
# ==================================================

run_tls_scanner() {

    CURRENT_STEP="TLSRealityScanner"

    step "[ EXTRA ] TLSREALITYSCANNER"

    if [[ "$SCANNER_ENABLED" != "YES" ]]; then

        SCANNER_STATUS="SKIPPED"

        info "TLSRealityScanner пропущен."

        return 0

    fi

    REPO_URL="https://github.com/XTLS/RealiTLScanner.git"

    # ---------- CHECK DEPENDENCIES ----------

    info "Проверка необходимых инструментов..."

    for cmd in git go python3 timeout; do

        if ! command -v "$cmd" >/dev/null 2>&1; then

            error "Не найдена команда: $cmd"

            SCANNER_STATUS="FAILED"

            return 0

        fi

    done

    # ---------- CHECK GO VERSION ----------

    GO_VERSION=$(go version | awk '{print $3}' | sed 's/^go//')

    if ! python3 - "$GO_VERSION" <<'PY'
import sys

parts = sys.argv[1].split(".")
major = int(parts[0])
minor = int(parts[1])

if (major, minor) < (1, 21):
    sys.exit(1)
PY
    then

        error "Требуется Go версии 1.21 или новее."
        error "Установленная версия: $GO_VERSION"

        SCANNER_STATUS="FAILED"

        return 0

    fi

    success "Go версии $GO_VERSION подходит."

    # ---------- DETECT SERVER IPv4 ----------

    info "Определение IPv4 и сетевого интерфейса..."

    SERVER_CIDR=$(ip -o -4 addr show dev "$DEFAULT_IFACE" scope global |
        awk 'NR==1 {print $4}')

    if [[ -z "$SERVER_CIDR" ]]; then

        error "Не удалось определить IPv4/CIDR сервера."

        SCANNER_STATUS="FAILED"

        return 0

    fi

    SCANNER_IPV4="${SERVER_CIDR%/*}"

    # Preserve the full interface CIDR without /24 truncation.

    SCANNER_CIDR="$SERVER_CIDR"

    info "Основной интерфейс: $DEFAULT_IFACE"
    info "IPv4 сервера: $SCANNER_IPV4"
    info "Полный CIDR сканирования: $SCANNER_CIDR"

    # ---------- CHECK GITHUB REPOSITORY ----------

    info "Проверка официального репозитория GitHub..."

    if ! git ls-remote --exit-code "$REPO_URL" HEAD >/dev/null 2>&1; then

        error "Репозиторий недоступен: $REPO_URL"

        SCANNER_STATUS="FAILED"

        return 0

    fi

    success "Официальный репозиторий доступен."

    # ---------- CLONE SOURCE ----------

    info "Получение актуальных исходников..."

    mkdir -p "$SCANNER_DIR"

    SOURCE_TEMP="$SCANNER_DIR/source.tmp"

    rm -rf "$SOURCE_TEMP"

    if ! git clone --depth 1 "$REPO_URL" "$SOURCE_TEMP"; then

        error "Не удалось получить исходники."

        SCANNER_STATUS="FAILED"

        return 0

    fi

    if [[ ! -f "$SOURCE_TEMP/go.mod" ||
          ! -f "$SOURCE_TEMP/main.go" ]]; then

        error "Структура репозитория не соответствует ожидаемой."

        rm -rf "$SOURCE_TEMP"

        SCANNER_STATUS="FAILED"

        return 0

    fi

    rm -rf "$SCANNER_DIR/source"

    mv "$SOURCE_TEMP" "$SCANNER_DIR/source"

    success "Исходники успешно получены."

    # ---------- BUILD ----------

    info "Компиляция TLSRealityScanner..."

    if ! (
        cd "$SCANNER_DIR/source"
        go build -o "$SCANNER_BINARY" .
    ); then

        error "Не удалось собрать TLSRealityScanner."

        SCANNER_STATUS="FAILED"

        return 0

    fi

    chmod 755 "$SCANNER_BINARY"

    if [[ ! -x "$SCANNER_BINARY" ]]; then

        error "Исполняемый файл не найден."

        SCANNER_STATUS="FAILED"

        return 0

    fi

    success "TLSRealityScanner установлен."

    # ---------- PREPARE SCAN ----------

    rm -f "$SCANNER_CSV"

    touch "$SCANNER_LOG"

    info "Подготовка сканирования..."

    echo ""

    info "Цель: $SCANNER_CIDR"
    info "Порт: 443/tcp"
    info "Количество потоков: 20"
    info "Timeout одного соединения: 3 секунды"
    info "Общее время сканирования: 180 секунд"

    echo ""

    # ---------- BACKGROUND SCAN ----------

    info "Запуск сканирования в фоновом режиме..."

    timeout \
        --signal=TERM \
        --kill-after=5s \
        180s \
        "$SCANNER_BINARY" \
        -addr "$SCANNER_CIDR" \
        -port 443 \
        -thread 20 \
        -timeout 3 \
        -out "$SCANNER_CSV" \
        > "$SCANNER_LOG" 2>&1 &

    SCANNER_PID=$!

    success "Сканер запущен. PID: $SCANNER_PID"

    info "Ожидание завершения сканирования..."

    set +e

    wait "$SCANNER_PID"

    SCAN_EXIT_CODE=$?

    set -e

    # ---------- SCAN STATUS ----------

    case "$SCAN_EXIT_CODE" in

        0)
            success "Сканирование завершено раньше лимита."
            ;;

        124|137)
            success "Достигнут лимит времени сканирования: 180 секунд."
            ;;

        *)
            error "Сканер завершился с кодом $SCAN_EXIT_CODE."
            info "Подробности: $SCANNER_LOG"
            ;;

    esac

    # ---------- CHECK RESULTS ----------

    info "Проверка полученных результатов..."

    if [[ ! -s "$SCANNER_CSV" ]]; then

        if [[ "$SCAN_EXIT_CODE" -eq 0 ||
              "$SCAN_EXIT_CODE" -eq 124 ||
              "$SCAN_EXIT_CODE" -eq 137 ]]; then

            SCANNER_STATUS="NO_RESULTS"

            printf "Результаты сканирования отсутствуют.\n" \
                > "$SCANNER_REPORT"

            info "TLS-серверы с подходящими результатами не обнаружены."

        else

            SCANNER_STATUS="FAILED"

            printf "Сканирование завершилось с ошибкой.\n" \
                > "$SCANNER_REPORT"

            info "CSV с результатами не создан."

        fi

        return 0

    fi

    # ---------- PROCESS CSV ----------

    info "Обработка CSV и подсчёт частотности доменов..."

    if ! python3 - "$SCANNER_CSV" "$SCANNER_REPORT" "$SCANNER_CIDR" <<'PY'
import csv
import sys
from collections import Counter

source = sys.argv[1]
report = sys.argv[2]
network = sys.argv[3]

domains = Counter()

with open(source, newline="", encoding="utf-8-sig") as file:

    reader = csv.DictReader(file)

    if not reader.fieldnames or "CERT_DOMAIN" not in reader.fieldnames:
        raise SystemExit("В CSV отсутствует колонка CERT_DOMAIN")

    for row in reader:

        domain = (row.get("CERT_DOMAIN") or "").strip().lower()

        if domain:
            domains[domain] += 1

with open(report, "w", encoding="utf-8") as file:

    file.write("\n")
    file.write("=" * 76 + "\n")
    file.write("          TLSREALITYSCANNER — РЕЗУЛЬТАТЫ СКАНИРОВАНИЯ\n")
    file.write("=" * 76 + "\n\n")

    file.write(f"Подсеть: {network}\n")
    file.write("Порт: 443/tcp\n")
    file.write("Лимит времени: 180 секунд\n\n")

    if not domains:

        file.write("Домены в сертификатах не обнаружены.\n")

    else:

        domain_width = max(
            len("Домены (cert-domain)"),
            max(len(domain) for domain in domains)
        )

        count_width = len("Счётчик частотности")

        separator = "-" * (domain_width + count_width + 4)

        file.write(
            f"{'Домены (cert-domain)':<{domain_width}}"
            f"    "
            f"{'Счётчик частотности':>{count_width}}\n"
        )

        file.write(separator + "\n")

        for domain, count in sorted(
            domains.items(),
            key=lambda item: (-item[1], item[0])
        ):

            file.write(
                f"{domain:<{domain_width}}"
                f"    "
                f"{count:>{count_width}}\n"
            )

        file.write(separator + "\n")

        file.write(
            f"Уникальных доменов: {len(domains)}\n"
        )

        file.write(
            f"Всего обнаружений: {sum(domains.values())}\n"
        )

PY
    then

        error "Не удалось обработать CSV."

        SCANNER_STATUS="FAILED"

        return 0

    fi

    # ---------- FINAL SCAN STATUS ----------

    if [[ "$SCAN_EXIT_CODE" -eq 0 ||
          "$SCAN_EXIT_CODE" -eq 124 ||
          "$SCAN_EXIT_CODE" -eq 137 ]]; then

        SCANNER_STATUS="COMPLETED"

    else

        SCANNER_STATUS="PARTIAL"

    fi

    success "Результаты успешно обработаны."

    info "CSV: $SCANNER_CSV"
    info "Отчёт: $SCANNER_REPORT"
    info "Лог: $SCANNER_LOG"

    return 0
}

# ---------- RUN OPTIONAL SCANNER ----------

run_tls_scanner

# ==================================================
# FINAL REPORT
# ==================================================

CURRENT_STEP="Итоговая проверка"

step "ИТОГОВЫЙ ОТЧЁТ"

echo ""

success "Обновление системы"
success "Установка необходимых пакетов"
success "TCP BBR"
success "FQ по умолчанию"
success "FQ на интерфейсе $DEFAULT_IFACE"
success "Отключение ICMP Ping"
success "Отключение IPv6"

echo ""

if [[ "$FIREWALL_STATUS" == "ACTIVE" ]]; then

    success "UFW: АКТИВЕН"

    echo ""

    printf "${WHITE}РАЗРЕШЁННЫЕ ПРАВИЛА FIREWALL:${RESET}\n"

    echo ""

    ufw status numbered

    echo ""

    info "Политика входящих соединений: deny"
    info "Политика исходящих соединений: allow"

else

    printf "${YELLOW}[ SKIP ]${RESET} Firewall не включался.\n"

fi

# ---------- TLSREALITYSCANNER FINAL REPORT ----------

echo ""

step "РЕЗУЛЬТАТЫ TLSREALITYSCANNER"

case "$SCANNER_STATUS" in

    COMPLETED)

        success "Сканирование завершено."

        echo ""

        cat "$SCANNER_REPORT"

        ;;

    PARTIAL)

        error "Сканирование завершилось с ошибкой."

        echo ""

        if [[ -f "$SCANNER_REPORT" ]]; then
            cat "$SCANNER_REPORT"
        fi

        ;;

    NO_RESULTS)

        info "Сканирование завершено. Результатов нет."

        echo ""

        if [[ -f "$SCANNER_REPORT" ]]; then
            cat "$SCANNER_REPORT"
        fi

        ;;

    FAILED)

        error "TLSRealityScanner не удалось запустить или обработать результаты."

        info "Основные этапы подготовки сервера выполнены."

        if [[ -f "$SCANNER_LOG" ]]; then
            info "Лог сканера: $SCANNER_LOG"
        fi

        ;;

    SKIPPED)

        info "Сканирование пропущено по выбору пользователя."

        ;;

esac

if [[ "$SCANNER_ENABLED" == "YES" ]]; then

    echo ""

    info "Подсеть сканирования: $SCANNER_CIDR"
    info "CSV: $SCANNER_CSV"
    info "Лог: $SCANNER_LOG"
    info "Отчёт: $SCANNER_REPORT"

fi

# ---------- FINISH ----------

echo ""

printf "${GREEN}"

echo "=============================================="
echo "                                              "
echo "          SERVER PREPARATION DONE             "
echo "                                              "
echo "       ВСЕ ЭТАПЫ УСПЕШНО ЗАВЕРШЕНЫ!           "
echo "                                              "
echo "=============================================="

printf "${RESET}"

echo ""

info "Лог выполнения: $LOG"
info "Конфигурация: $CONFIG"

echo ""

printf "${YELLOW}ВНИМАНИЕ: рекомендуется перезагрузить сервер.${RESET}\n"

echo ""

printf "${WHITE}Для перезагрузки выполните:${RESET}\n"
printf "${GREEN}reboot${RESET}\n"

echo ""
