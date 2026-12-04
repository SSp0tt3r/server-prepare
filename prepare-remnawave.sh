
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

# ---------- OUTPUT ----------

success() {
    echo -e "${GREEN}[  OK  ]${RESET} $1"
}

error() {
    echo -e "${RED}[ ERROR ]${RESET} $1"
}

info() {
    echo -e "${BLUE}[ INFO ]${RESET} $1"
}

step() {
    echo ""
    echo -e "${MAGENTA}==========================================${RESET}"
    echo -e "${WHITE} $1${RESET}"
    echo -e "${MAGENTA}==========================================${RESET}"
}

# ---------- ERROR HANDLER ----------

CURRENT_STEP="Инициализация"

trap 'rc=$?; error "Этап: ${CURRENT_STEP}. Команда завершилась с ошибкой (код ${rc}). Строка: ${LINENO}. Подробности: ${LOG}"; exit "$rc"' ERR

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

clear

echo -e "${MAGENTA}"
echo "=============================================="
echo "                                              "
echo "       REMNAWAVE NODE PREPARATION             "
echo "                                              "
echo "              UBUNTU 24.04                    "
echo "                                              "
echo "=============================================="
echo -e "${RESET}"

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

# ---------- NONINTERACTIVE ----------

export DEBIAN_FRONTEND=noninteractive

# ---------- STEP 1 ----------

CURRENT_STEP="Обновление системы"

step "[ 1/4 ] ОБНОВЛЕНИЕ СИСТЕМЫ"

info "Обновление списка пакетов..."

apt-get update

success "Список пакетов обновлён."

info "Установка обновлений..."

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

CURRENT_STEP="Включение TCP BBR"

step "[ 2/4 ] ВКЛЮЧЕНИЕ TCP BBR"

info "Проверка поддержки BBR ядром..."

if ! grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
    error "Текущее ядро не поддерживает BBR."
    exit 1
fi

info "Настройка алгоритма FQ и BBR..."

cat > "$CONFIG" <<'EOF'
# Remnawave server configuration

# TCP BBR
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

sysctl --system

if [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" != "bbr" ]]; then
    error "Не удалось активировать BBR."
    exit 1
fi

if [[ "$(sysctl -n net.core.default_qdisc)" != "fq" ]]; then
    error "Не удалось активировать FQ."
    exit 1
fi

success "TCP BBR успешно включён."
success "Алгоритм очередей FQ успешно включён."
success "ЭТАП 2 ЗАВЕРШЁН."

# ---------- STEP 3 ----------

CURRENT_STEP="Отключение ICMP Ping"

step "[ 3/4 ] ОТКЛЮЧЕНИЕ ICMP PING"

info "Добавление параметра ICMP..."

cat >> "$CONFIG" <<'EOF'

# Disable ICMP Echo Requests
net.ipv4.icmp_echo_ignore_all = 1
EOF

sysctl --system

if [[ "$(sysctl -n net.ipv4.icmp_echo_ignore_all)" != "1" ]]; then
    error "Не удалось отключить ICMP Echo Requests."
    exit 1
fi

success "Ответы на входящие ICMP Ping отключены."
success "ЭТАП 3 ЗАВЕРШЁН."

# ---------- STEP 4 ----------

CURRENT_STEP="Отключение IPv6"

step "[ 4/4 ] ОТКЛЮЧЕНИЕ IPv6"

info "Добавление параметров отключения IPv6..."

cat >> "$CONFIG" <<'EOF'

# Disable IPv6
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF

sysctl --system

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
echo -e "${GREEN}[  OK  ]${RESET} Обновление системы"
echo -e "${GREEN}[  OK  ]${RESET} Установка необходимых пакетов"
echo -e "${GREEN}[  OK  ]${RESET} TCP BBR"
echo -e "${GREEN}[  OK  ]${RESET} FQ"
echo -e "${GREEN}[  OK  ]${RESET} Отключение ICMP Ping"
echo -e "${GREEN}[  OK  ]${RESET} Отключение IPv6"

echo ""
echo -e "${GREEN}"
echo "=============================================="
echo "                                              "
echo "          SERVER PREPARATION DONE            "
echo "                                              "
echo "       ВСЕ ЭТАПЫ УСПЕШНО ЗАВЕРШЕНЫ!           "
echo "                                              "
echo "=============================================="
echo -e "${RESET}"

echo ""
info "Лог выполнения: $LOG"
info "Конфигурация: $CONFIG"

echo ""
echo -e "${YELLOW}ВНИМАНИЕ: рекомендуется перезагрузить сервер.${RESET}"
echo ""
echo -e "${WHITE}Для перезагрузки выполните:${RESET}"
echo -e "${GREEN}reboot${RESET}"
echo ""
