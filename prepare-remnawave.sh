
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
EXTRA_PORTS=()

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

apt-get install -y "${PACKAGES[@]}"

for package in curl wget nano sudo iproute2; do
    if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q "install ok installed"; then
        error "Пакет $package не установлен."
        exit 1
    fi
done

if [[ "$FIREWALL_ENABLED" == "YES" ]]; then
    if ! dpkg-query -W -f='${Status}' ufw 2>/dev/null | grep -q "install ok installed"; then
        error "Не удалось установить UFW."
        exit 1
    fi
    success "UFW установлен."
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

    # Если переменная SSH_CONNECTION недоступна,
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
        if [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )); then
            ufw allow "${SSH_PORT}/tcp" comment 'Current SSH port'
            success "Дополнительно разрешён текущий SSH-порт: $SSH_PORT/tcp"
        fi
    fi

    success "Разрешены 22/tcp и 443/tcp."

    # ---------- EXTRA PORTS INPUT ----------

    echo ""
    info "Теперь можно добавить собственные порты."
    echo ""
    echo -e "${WHITE}Формат ввода (через запятую):${RESET}"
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
