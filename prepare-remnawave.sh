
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

step "[ 0/4 ] ПРОВЕРКА СИСТЕМЫ"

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

export DEBIAN_FRONTEND=noninteractive

# ---------- STEP 1 ----------

CURRENT_STEP="Обновление системы"

step "[ 1/4 ] ОБНОВЛЕНИЕ СИСТЕМЫ"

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

apt-get install -y \
    curl \
    wget \
    nano \
    sudo \
    ca-certificates \
    gnupg \
    lsb-release \
    iproute2 \
    net-tools

for package in curl wget nano sudo iproute2; do
    if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q "install ok installed"; then
        error "Пакет $package не установлен."
        exit 1
    fi
done

success "Необходимые пакеты установлены."
success "ЭТАП 1 ЗАВЕРШЁН."

# ---------- STEP 2 ----------

CURRENT_STEP="Включение TCP BBR и FQ"

step "[ 2/4 ] ВКЛЮЧЕНИЕ TCP BBR"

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

success "FQ установлен как алгоритм очередей по умолчанию."

# Проверка фактического сетевого интерфейса

DEFAULT_IFACE=$(ip -4 route show default | awk 'NR==1 {print $5}')

if [[ -z "$DEFAULT_IFACE" ]]; then
    error "Не найден интерфейс с маршрутом IPv4 по умолчанию."
    exit 1
fi

info "Основной сетевой интерфейс: $DEFAULT_IFACE"

info "Применение FQ непосредственно к интерфейсу..."

tc qdisc replace dev "$DEFAULT_IFACE" root fq

if ! tc qdisc show dev "$DEFAULT_IFACE" | grep -qE '^qdisc fq '; then
    error "FQ не применился к интерфейсу $DEFAULT_IFACE."
    exit 1
fi

success "FQ фактически активирован на $DEFAULT_IFACE."
success "ЭТАП 2 ЗАВЕРШЁН."

# ---------- STEP 3 ----------

CURRENT_STEP="Отключение ICMP Ping"

step "[ 3/4 ] ОТКЛЮЧЕНИЕ ICMP PING"

info "Проверка параметра ICMP..."

if [[ "$(sysctl -n net.ipv4.icmp_echo_ignore_all)" != "1" ]]; then
    error "ICMP Echo Requests не отключены."
    exit 1
fi

success "net.ipv4.icmp_echo_ignore_all = 1"
success "Ответы на входящие ICMP Ping отключены."
success "ЭТАП 3 ЗАВЕРШЁН."

# ---------- STEP 4 ----------

CURRENT_STEP="Отключение IPv6"

step "[ 4/4 ] ОТКЛЮЧЕНИЕ IPv6"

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

# ---------- FINAL REPORT ----------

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
printf "${GREEN}"
echo "=============================================="
echo "                                              "
echo "          SERVER PREPARATION DONE            "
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
