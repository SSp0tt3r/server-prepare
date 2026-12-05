
#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# Remnawave Node Preparation Script
# Ubuntu 24.04 LTS
#
# Возможности:
#   - Обновление системы
#   - Настройка UFW Firewall (опционально)
#   - Настройка TCP BBR / FQ
#   - Отключение ICMP echo
#   - Отключение IPv6
#   - RealiTLScanner v0.2.1 (опционально)
#   - Infinity mode с ограничением 180 секунд
#   - Обработка CERT_DOMAIN из CSV
#
# Запуск с GitHub:
# curl -fsSL "RAW_GITHUB_URL" -o /tmp/remnawave-prepare.sh &&
# sudo bash /tmp/remnawave-prepare.sh
# ============================================================

# -------------------- НАСТРОЙКИ --------------------

LOG_FILE="/var/log/remnawave-prepare.log"
SYSCTL_FILE="/etc/sysctl.d/99-remnawave.conf"

SCANNER_DIR="/opt/realitlscanner"
SCANNER_BINARY="/usr/local/bin/RealiTLScanner"

SCANNER_URL="https://github.com/XTLS/RealiTLScanner/releases/download/v0.2.1/RealiTLScanner-linux-64"

SCANNER_CSV="$SCANNER_DIR/results.csv"
SCANNER_LOG="/var/log/realitlscanner.log"
SCANNER_REPORT="/var/log/realitlscanner-report.txt"

SCANNER_DURATION=180
SCANNER_THREADS=20
SCANNER_TIMEOUT=3
SCANNER_PORT=443

FIREWALL_ENABLED="NO"
SCANNER_ENABLED="NO"

FIREWALL_STATUS="SKIPPED"
SCANNER_STATUS="SKIPPED"

SCANNER_IPV4=""
SCANNER_EXIT_CODE="N/A"
SCANNER_DOMAINS_COUNT=0
SCANNER_UNIQUE_COUNT=0

# -------------------- ЦВЕТА --------------------

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# -------------------- ЛОГИРОВАНИЕ --------------------

mkdir -p "$(dirname "$LOG_FILE")"
touch "$LOG_FILE"

exec > >(tee -a "$LOG_FILE") 2>&1

log() {
    echo -e "${BLUE}[$(date '+%Y-%m-%d %H:%M:%S')]${NC} $*"
}

success() {
    echo -e "${GREEN}[ OK ]${NC} $*"
}

warning() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

error() {
    echo -e "${RED}[FAIL]${NC} $*"
}

on_error() {
    local exit_code=$?
    error "Ошибка выполнения. Код: $exit_code. Строка: ${BASH_LINENO[0]:-unknown}"
    error "Подробности находятся в $LOG_FILE"
    exit "$exit_code"
}

trap on_error ERR

# -------------------- ПРОВЕРКА ROOT --------------------

if [[ "$EUID" -ne 0 ]]; then
    echo "Запусти скрипт от root:"
    echo "sudo bash $0"
    exit 1
fi

# -------------------- ПРОВЕРКА ТЕРМИНАЛА --------------------

if [[ ! -r /dev/tty || ! -w /dev/tty ]]; then
    echo "Ошибка: скрипт требует интерактивный терминал."
    echo "Запусти его из SSH-сессии или локальной консоли."
    exit 1
fi

# -------------------- ПРОВЕРКА ОС --------------------

log "Проверка операционной системы..."

if [[ ! -f /etc/os-release ]]; then
    error "Не найден /etc/os-release"
    exit 1
fi

source /etc/os-release

if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "24.04" ]]; then
    error "Скрипт предназначен для Ubuntu 24.04 LTS."
    exit 1
fi

success "Обнаружена Ubuntu 24.04 LTS"

# ============================================================
# ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
# ============================================================

ask_yes_no() {
    local prompt="$1"
    local answer

    while true; do
        printf "%s [y/n]: " "$prompt" > /dev/tty

        if ! IFS= read -r answer < /dev/tty; then
            error "Не удалось прочитать ответ из терминала."
            return 2
        fi

        case "${answer,,}" in
            y|yes|д|да)
                return 0
                ;;
            n|no|н|нет)
                return 1
                ;;
            *)
                printf "Введите y или n.\n" > /dev/tty
                ;;
        esac
    done
}

# ============================================================
# ВОПРОСЫ ПОЛЬЗОВАТЕЛЮ
# ============================================================

echo
echo "============================================================"
echo "             НАСТРОЙКА REMNAWAVE NODE"
echo "============================================================"
echo

# Вопрос №1: Firewall

if ask_yes_no "Включить и настроить UFW Firewall?"; then
    FIREWALL_ENABLED="YES"
else
    result=$?
    [[ "$result" -eq 1 ]] || exit "$result"
    FIREWALL_ENABLED="NO"
fi

# Вопрос №2: Scanner
# Не зависит от ответа про Firewall.

if ask_yes_no "Запустить RealiTLScanner в Infinity mode на 180 секунд?"; then
    SCANNER_ENABLED="YES"
else
    result=$?
    [[ "$result" -eq 1 ]] || exit "$result"
    SCANNER_ENABLED="NO"
fi

echo
log "Настройки пользователя:"
log "UFW Firewall: $FIREWALL_ENABLED"
log "RealiTLScanner: $SCANNER_ENABLED"
echo

# ============================================================
# ОБНОВЛЕНИЕ СИСТЕМЫ
# ============================================================

log "Обновление списка пакетов..."

apt-get update

log "Установка обновлений..."

DEBIAN_FRONTEND=noninteractive apt-get upgrade -y

log "Установка необходимых утилит..."

PACKAGES=(
    ca-certificates
    curl
    wget
    iproute2
    python3
    sudo
)

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then
    PACKAGES+=(ufw)
fi

DEBIAN_FRONTEND=noninteractive apt-get install -y "${PACKAGES[@]}"

success "Системные пакеты установлены"

# ============================================================
# НАСТРОЙКА UFW FIREWALL
# ============================================================

configure_firewall() {
    log "Начало настройки UFW Firewall..."

    local ssh_port="22"
    local additional_ports
    local port
    local detected_port

    # Определение SSH-порта.
    if command -v sshd >/dev/null 2>&1; then
        detected_port=$(sshd -T 2>/dev/null |
            awk '$1 == "port" {print $2; exit}' || true)

        if [[ "$detected_port" =~ ^[0-9]+$ ]]; then
            ssh_port="$detected_port"
        fi
    fi

    log "SSH-порт: $ssh_port"

    ufw default deny incoming
    ufw default allow outgoing

    # Стандартные порты.
    ufw allow 22/tcp
    ufw allow 443/tcp

    # Текущий SSH-порт.
    ufw allow "$ssh_port/tcp"

    # Дополнительные порты.
    echo
    printf "Дополнительные TCP-порты через запятую (Enter — пропустить): " > /dev/tty

    if ! IFS= read -r additional_ports < /dev/tty; then
        error "Не удалось прочитать дополнительные порты."
        return 1
    fi

    if [[ -n "$additional_ports" ]]; then
        IFS=',' read -ra PORT_ARRAY <<< "$additional_ports"

        for port in "${PORT_ARRAY[@]}"; do
            port="$(echo "$port" | xargs)"

            if [[ "$port" =~ ^[0-9]+$ ]] &&
               (( port >= 1 && port <= 65535 )); then

                ufw allow "$port/tcp"
                log "Разрешён TCP-порт $port"
            else
                warning "Некорректный порт пропущен: $port"
            fi
        done
    fi

    # Включение Firewall.
    ufw --force enable

    success "UFW Firewall настроен и включён."

    ufw status verbose

    FIREWALL_STATUS="ENABLED"
}

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then
    configure_firewall
else
    log "Настройка Firewall пропущена."
    FIREWALL_STATUS="SKIPPED"
fi

# ============================================================
# СИСТЕМНЫЕ СЕТЕВЫЕ НАСТРОЙКИ
# ============================================================

configure_sysctl() {
    log "Настройка сетевых параметров ядра..."

    modprobe tcp_bbr 2>/dev/null || true

    cat > "$SYSCTL_FILE" <<'EOF'
# Remnawave Node network optimizations

# TCP congestion control
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# Disable ICMP echo replies
net.ipv4.icmp_echo_ignore_all = 1

# Disable IPv6
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF

    sysctl --system

    success "Сетевые параметры применены."
}

configure_sysctl

# ============================================================
# ОПРЕДЕЛЕНИЕ ОСНОВНОГО ИНТЕРФЕЙСА И IPv4
# ============================================================

detect_server_ipv4() {
    log "Определение основного сетевого интерфейса..."

    local default_route

    default_route=$(ip -4 route show default | awk 'NR == 1 {print $0}')

    DEFAULT_IFACE=$(awk '{
        for (i = 1; i <= NF; i++) {
            if ($i == "dev") {
                print $(i + 1)
                exit
            }
        }
    }' <<< "$default_route")

    if [[ -z "$DEFAULT_IFACE" ]]; then
        error "Не удалось определить основной сетевой интерфейс."
        return 1
    fi

    log "Основной интерфейс: $DEFAULT_IFACE"

    SCANNER_IPV4=$(ip -o -4 addr show dev "$DEFAULT_IFACE" scope global |
        awk 'NR == 1 {
            split($4, address, "/");
            print address[1]
        }')

    if [[ -z "$SCANNER_IPV4" ]]; then
        error "Не удалось определить IPv4 основного интерфейса."
        return 1
    fi

    log "IPv4 сервера: $SCANNER_IPV4"

    return 0
}

# ============================================================
# УСТАНОВКА REALITLSCANNER
# ============================================================

install_scanner() {
    log "Установка RealiTLScanner v0.2.1..."

    mkdir -p "$SCANNER_DIR"

    rm -f "$SCANNER_BINARY"
    rm -f "$SCANNER_CSV"

    log "Загрузка готового Linux-бинарника..."

    if ! wget -q --show-progress -O "$SCANNER_BINARY" "$SCANNER_URL"; then
        error "Не удалось скачать RealiTLScanner."
        rm -f "$SCANNER_BINARY"
        SCANNER_STATUS="FAILED"
        return 1
    fi

    # Проверка ELF-заголовка.
    local elf_header

    elf_header=$(od -An -tx1 -N4 "$SCANNER_BINARY" | tr -d ' \n')

    if [[ "$elf_header" != "7f454c46" ]]; then
        error "Скачанный файл не является Linux ELF-бинарником."
        rm -f "$SCANNER_BINARY"
        SCANNER_STATUS="FAILED"
        return 1
    fi

    chmod +x "$SCANNER_BINARY"

    if [[ ! -x "$SCANNER_BINARY" ]]; then
        error "Не удалось сделать RealiTLScanner исполняемым."
        SCANNER_STATUS="FAILED"
        return 1
    fi

    success "RealiTLScanner v0.2.1 установлен."
    return 0
}

# ============================================================
# ОБРАБОТКА CSV
# ============================================================

process_scanner_results() {
    log "Обработка результатов RealiTLScanner..."

    if [[ ! -s "$SCANNER_CSV" ]]; then
        warning "CSV-файл отсутствует или пуст."
        SCANNER_STATUS="NO_RESULTS"
        return 0
    fi

    local summary_file="$SCANNER_DIR/summary.txt"

    if python3 - "$SCANNER_CSV" "$SCANNER_REPORT" "$summary_file" <<'PYTHON'
import csv
import sys
from collections import Counter
from datetime import datetime

csv_path = sys.argv[1]
report_path = sys.argv[2]
summary_path = sys.argv[3]

domains = Counter()
total_rows = 0

try:
    with open(csv_path, "r", encoding="utf-8-sig", newline="") as file:
        reader = csv.DictReader(file)

        if not reader.fieldnames:
            raise ValueError("CSV не содержит заголовков")

        cert_column = None

        for field in reader.fieldnames:
            if field and field.strip().upper() == "CERT_DOMAIN":
                cert_column = field
                break

        if cert_column is None:
            raise ValueError("В CSV отсутствует колонка CERT_DOMAIN")

        for row in reader:
            total_rows += 1
            domain = (row.get(cert_column) or "").strip().lower()

            if domain:
                domains[domain] += 1

except Exception as exc:
    with open(summary_path, "w", encoding="utf-8") as file:
        file.write("0\n0\nERROR\n")

    with open(report_path, "w", encoding="utf-8") as file:
        file.write("Ошибка обработки CSV: " + str(exc) + "\n")

    print("Ошибка обработки CSV:", exc)
    sys.exit(1)

unique_count = len(domains)

lines = []
lines.append("=" * 72)
lines.append("             REALITLSCANNER — ОТЧЁТ")
lines.append("=" * 72)
lines.append("Время формирования: " + datetime.now().strftime("%Y-%m-%d %H:%M:%S"))
lines.append("")
lines.append(f"Всего обработано строк CSV: {total_rows}")
lines.append(f"Уникальных CERT_DOMAIN: {unique_count}")
lines.append("")
lines.append("ЧАСТОТА CERT_DOMAIN")
lines.append("-" * 72)

if domains:
    name_width = min(
        max(max(len(name) for name in domains), len("CERT_DOMAIN")),
        55
    )

    lines.append(f"{'CERT_DOMAIN':<{name_width}}  {'COUNT':>8}")
    lines.append("-" * 72)

    for domain, count in sorted(
        domains.items(),
        key=lambda item: (-item[1], item[0])
    ):
        display_name = domain

        if len(display_name) > name_width:
            display_name = display_name[:name_width - 3] + "..."

        lines.append(f"{display_name:<{name_width}}  {count:>8}")
else:
    lines.append("Домены CERT_DOMAIN не обнаружены.")

lines.append("")
lines.append("=" * 72)

report = "\n".join(lines)

with open(report_path, "w", encoding="utf-8") as file:
    file.write(report + "\n")

with open(summary_path, "w", encoding="utf-8") as file:
    file.write(f"{total_rows}\n")
    file.write(f"{unique_count}\n")
    file.write("OK\n")

print()
print(report)
print()
print("Отчёт сохранён:", report_path)
PYTHON
    then
        :
    else
        warning "Не удалось полностью обработать CSV."
        SCANNER_STATUS="PARTIAL"
        return 0
    fi

    if [[ -f "$summary_file" ]]; then
        SCANNER_DOMAINS_COUNT=$(sed -n '1p' "$summary_file")
        SCANNER_UNIQUE_COUNT=$(sed -n '2p' "$summary_file")
    fi

    if (( SCANNER_UNIQUE_COUNT > 0 )); then
        success "Найдено уникальных доменов: $SCANNER_UNIQUE_COUNT"
    else
        warning "В результатах нет CERT_DOMAIN."
    fi

    return 0
}

# ============================================================
# ЗАПУСК REALITLSCANNER
# ============================================================

run_tls_scanner() {
    echo
    log "============================================================"
    log "             REALITLSCANNER — INFINITY MODE"
    log "============================================================"

    if ! detect_server_ipv4; then
        SCANNER_STATUS="FAILED"
        return 0
    fi

    if ! install_scanner; then
        warning "Установка сканера не выполнена."
        return 0
    fi

    log "Режим: Infinity mode"
    log "Начальный IPv4: $SCANNER_IPV4"
    log "Порт: $SCANNER_PORT"
    log "Потоки: $SCANNER_THREADS"
    log "Таймаут подключения: ${SCANNER_TIMEOUT}s"
    log "Общее время сканирования: ${SCANNER_DURATION}s"

    warning "Сканирование может создавать заметную сетевую нагрузку. Используй его только в рамках разрешённого доступа."

    rm -f "$SCANNER_CSV"
    touch "$SCANNER_LOG"

    log "Запуск сканера..."

    # Только IPv4 без CIDR — Infinity mode.
    # Максимальное время работы — 180 секунд.
    timeout \
        --signal=TERM \
        --kill-after=5s \
        "${SCANNER_DURATION}s" \
        "$SCANNER_BINARY" \
        -addr "$SCANNER_IPV4" \
        -port "$SCANNER_PORT" \
        -thread "$SCANNER_THREADS" \
        -timeout "$SCANNER_TIMEOUT" \
        -out "$SCANNER_CSV" \
        > >(tee -a "$SCANNER_LOG") 2>&1 &

    local scanner_pid=$?

    log "Ожидание завершения сканирования (максимум 180 секунд)..."

    if wait "$scanner_pid"; then
        SCANNER_EXIT_CODE=0
        SCANNER_STATUS="COMPLETED"
        success "Сканер завершился самостоятельно."
    else
        SCANNER_EXIT_CODE=$?

        if [[ "$SCANNER_EXIT_CODE" -eq 124 ]]; then
            SCANNER_STATUS="PARTIAL"
            warning "Достигнут лимит 180 секунд. Сканирование остановлено."
        elif [[ "$SCANNER_EXIT_CODE" -eq 137 || "$SCANNER_EXIT_CODE" -eq 143 ]]; then
            SCANNER_STATUS="PARTIAL"
            warning "Процесс сканера был остановлен."
        else
            SCANNER_STATUS="FAILED"
            warning "Сканер завершился с кодом $SCANNER_EXIT_CODE."
        fi
    fi

    sleep 1

    process_scanner_results

    if [[ "$SCANNER_STATUS" == "COMPLETED" && ! -s "$SCANNER_CSV" ]]; then
        SCANNER_STATUS="NO_RESULTS"
    fi

    if [[ "$SCANNER_STATUS" == "PARTIAL" && ! -s "$SCANNER_CSV" ]]; then
        SCANNER_STATUS="NO_RESULTS"
    fi

    echo
    log "Сканирование завершено."
    log "CSV: $SCANNER_CSV"
    log "Лог: $SCANNER_LOG"
    log "Отчёт: $SCANNER_REPORT"
}

# ============================================================
# ОПЦИОНАЛЬНЫЙ ЭТАП СКАНИРОВАНИЯ
# ============================================================

if [[ "$SCANNER_ENABLED" == "YES" ]]; then
    run_tls_scanner
else
    log "Этап RealiTLScanner пропущен по выбору пользователя."
    SCANNER_STATUS="SKIPPED"
fi

# ============================================================
# ИТОГОВЫЙ ОТЧЁТ
# ============================================================

echo
echo "============================================================"
echo "             REMNAWAVE NODE — ИТОГОВЫЙ ОТЧЁТ"
echo "============================================================"

echo
echo "Система:"
echo "  ОС: Ubuntu 24.04 LTS"
echo "  Обновление пакетов: выполнено"

echo
echo "Firewall:"
echo "  UFW: $FIREWALL_STATUS"

if [[ "$FIREWALL_STATUS" == "ENABLED" ]]; then
    ufw status
fi

echo
echo "Сетевые настройки:"
echo "  TCP congestion control: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
echo "  Default qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown)"
echo "  ICMP echo ignore: $(sysctl -n net.ipv4.icmp_echo_ignore_all 2>/dev/null || echo unknown)"
echo "  IPv6 disabled: $(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo unknown)"

echo
echo "RealiTLScanner:"
echo "  Статус: $SCANNER_STATUS"

if [[ "$SCANNER_ENABLED" == "YES" ]]; then
    echo "  Версия: v0.2.1"
    echo "  Режим: Infinity mode"
    echo "  Начальный IPv4: ${SCANNER_IPV4:-не определён}"
    echo "  Лимит времени: ${SCANNER_DURATION} секунд"
    echo "  Код завершения: $SCANNER_EXIT_CODE"
    echo "  Всего строк CSV: $SCANNER_DOMAINS_COUNT"
    echo "  Уникальных CERT_DOMAIN: $SCANNER_UNIQUE_COUNT"
    echo "  CSV: $SCANNER_CSV"
    echo "  Лог: $SCANNER_LOG"
    echo "  Отчёт: $SCANNER_REPORT"
fi

echo
echo "Основной лог:"
echo "  $LOG_FILE"

echo
echo "============================================================"
echo "             ПОДГОТОВКА ЗАВЕРШЕНА"
echo "============================================================"

success "Скрипт завершил работу."
