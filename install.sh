#!/bin/bash

# Цвета для оформления
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
NC='\033[0m' # No Color

# Функция для красивого прогресс-бара
progress_bar() {
    local duration=$1
    local message=$2
    local width=40
    local sleep_interval=$(echo "scale=4; $duration / $width" | bc)
    
    echo -ne "${YELLOW}[*] $message\n${NC}"
    echo -ne "${BLUE}["
    for ((i=0; i<$width; i++)); do
        echo -ne " "
    done
    echo -ne "] 0%${NC}"
    
    for ((i=1; i<=$width; i++)); do
        sleep $sleep_interval
        local percent=$((i * 100 / width))
        echo -ne "\r${BLUE}["
        for ((j=0; j<i; j++)); do echo -ne "█"; done
        for ((j=i; j<$width; j++)); do echo -ne " "; done
        echo -ne "] $percent%${NC}"
    done
    echo -e "\n${GREEN}[✓] Завершено!${NC}\n"
}

# Красивый вывод tetrixuno fix с символом W
show_logo() {
    clear
    echo -e "${PURPLE}"
    echo "██╗    ██╗    ██╗"
    echo "██║    ██║    ██║"
    echo "██║ █╗ ██║ █╗ ██║"
    echo "██║███╗██║███╗██║"
    echo "╚███╔███╔███╔███╔╝"
    echo " ╚══╝╚══╝╚══╝╚══╝ "
    echo -e "${CYAN}========================================"
    echo -e "${WHITE}      T E T R I X U N O   F I X         "
    echo -e "${CYAN}========================================"
    echo -e "${NC}"
}

# Проверка на root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}[!] Этот скрипт должен быть запущен от имени root${NC}" 
   exit 1
fi

# Функция определения порта SSH
get_ssh_port() {
    SSH_PORT=$(sshd -T 2>/dev/null | grep '^port ' | awk '{print $2}' || echo 22)
    echo "$SSH_PORT"
}

# Функция отката (удаление всех правил)
rollback() {
    echo -e "${YELLOW}[*] Подготовка к очистке системы...${NC}"
    
    # Остановка сервисов zapret2 если есть
    systemctl stop mtpr-zapret2.service >/dev/null 2>&1
    systemctl disable mtpr-zapret2.service >/dev/null 2>&1
    rm -f /etc/systemd/system/mtpr-zapret2.service
    
    # Удаление nftables таблиц zapret2
    if command -v nft >/dev/null 2>&1; then
        nft delete table ip MTProto >/dev/null 2>&1
    fi

    # Очистка iptables
    iptables -D INPUT -j MTPR_SYNFIX >/dev/null 2>&1
    iptables -F MTPR_SYNFIX >/dev/null 2>&1
    iptables -X MTPR_SYNFIX >/dev/null 2>&1
    iptables -t mangle -F PREROUTING >/dev/null 2>&1
    
    # Сохранение пустого состояния
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1
    fi
    
    progress_bar 3 "Удаление старых правил и очистка конфигурации"
}

# Функция установки V3 (IPTables u32)
install_v3() {
    local ports=$1
    echo -e "${YELLOW}[*] Настройка Fix V3 (IPTables + u32)...${NC}"
    
    # Разрешаем SSH
    SSH_PORT=$(get_ssh_port)
    iptables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT

    # Настройка цепочки
    iptables -N MTPR_SYNFIX 2>/dev/null || true
    iptables -F MTPR_SYNFIX
    iptables -D INPUT -j MTPR_SYNFIX 2>/dev/null || true
    iptables -I INPUT 2 -j MTPR_SYNFIX

    # Маркировка iOS
    iptables -t mangle -F PREROUTING 2>/dev/null || true
    iptables -t mangle -A PREROUTING \
        -m u32 --u32 "32 & 0x00FFFFFF = 0x0002FFFF && 40 & 0xFF000000 = 0x02000000 && 44 & 0xFFFF0000 = 0x01030000 && 48 & 0xFFFFFF00 = 0x01010800 && 60 & 0xFFFFFFFF = 0x04020000" \
        -j MARK --set-mark 0x400

    IFS=',' read -ra ADDR <<< "$ports"
    for port in "${ADDR[@]}"; do
        port=$(echo $port | xargs)
        iptables -A MTPR_SYNFIX -p tcp --dport $port --syn -m mark --mark 0x400 -j ACCEPT
        iptables -A MTPR_SYNFIX -p tcp --dport $port --syn \
            -m hashlimit --hashlimit-name "mtp_$port" --hashlimit-mode srcip \
            --hashlimit-upto 54/minute --hashlimit-burst 1 \
            --hashlimit-htable-expire 60000 --hashlimit-htable-size 32768 -j ACCEPT
        iptables -A MTPR_SYNFIX -p tcp --dport $port --syn -j REJECT --reject-with tcp-reset
    done
    iptables -A MTPR_SYNFIX -j RETURN
    netfilter-persistent save > /dev/null 2>&1
    
    progress_bar 5 "Применение фильтрации трафика V3 и оптимизация ядра"
}

# Функция установки V4 (Zapret2)
install_v4() {
    local ports=$1
    echo -e "${YELLOW}[*] Настройка Fix V4 (Zapret2 + NFQWS)...${NC}"
    
    # Установка зависимостей
    apt update && apt install -y curl tar nftables bc > /dev/null 2>&1
    
    # Скачивание zapret2 (nfqws2)
    ZAPRET_DIR="/opt/zapret2"
    mkdir -p "$ZAPRET_DIR/bin"
    
    ARCH=$(uname -m)
    if [ "$ARCH" == "x86_64" ]; then Z_ARCH="linux-x86_64"; else Z_ARCH="linux-arm64"; fi
    
    TEMP_TAR="/tmp/zapret2.tar.gz"
    curl -fsSL "https://github.com/bol-van/zapret2/releases/download/v1.0.3/zapret2-v1.0.3.tar.gz" -o "$TEMP_TAR"
    tar xzf "$TEMP_TAR" -C /tmp/
    cp "/tmp/zapret2-v1.0.3/binaries/$Z_ARCH/nfqws2" "$ZAPRET_DIR/bin/"
    chmod +x "$ZAPRET_DIR/bin/nfqws2"
    
    # Создание конфига nfqws2
    cat > "$ZAPRET_DIR/nfqws.conf" << EOF
-- Zapret2 MTProto V4
function lets_resend(ctx, desync)
    if bitand(desync.dis.tcp.th_flags, TH_SYN + TH_ACK) == TH_SYN then
        -- iOS bypass
        if desync.dis.tcp.th_win == 65535 then return VERDICT_PASS end
    end
    if bitand(desync.dis.tcp.th_flags, TH_SYN + TH_ACK) == (TH_SYN + TH_ACK) then
        desync.dis.tcp.th_win = 1400
        return VERDICT_MODIFY
    end
    if direction_check(desync) and bitand(desync.dis.tcp.th_flags, TH_SYN + TH_ACK) == (TH_ACK) then
        desync.dis.tcp.th_win = 10
        return VERDICT_MODIFY
    end
    if #desync.dis.payload == 0 or desync.track == nil or desync.track.pos.client.tcp.rseq ~= 1 then
        return VERDICT_PASS
    end
    local len = 400
    first = string.sub(desync.dis.payload, 1, len)
    second = string.sub(desync.dis.payload, len + 1, 2 * len)
    third = string.sub(desync.dis.payload, 2 * len + 1)
    rawsend_payload_segmented(desync, first)
    rawsend_payload_segmented(desync, third, 2 * len)
    desync.arg["badsum"] = true
    rawsend_payload_segmented(desync, second, len)
    return VERDICT_DROP
end
EOF

    # Создание скрипта запуска
    cat > "/usr/local/sbin/mtpr-v4-start.sh" << EOF
#!/bin/bash
nft delete table ip MTProto 2>/dev/null || true
nft add table ip MTProto
nft "add chain ip MTProto postrouting { type filter hook postrouting priority 100; policy accept; }"
nft "add rule ip MTProto postrouting tcp sport { $ports } queue flags bypass to 200"
nft "add chain ip MTProto prerouting { type filter hook prerouting priority -100; policy accept; }"
nft "add rule ip MTProto prerouting tcp dport { $ports } queue flags bypass to 200"
exec $ZAPRET_DIR/bin/nfqws2 --qnum=200 --lua=$ZAPRET_DIR/nfqws.conf
EOF
    chmod +x /usr/local/sbin/mtpr-v4-start.sh

    # Создание сервиса
    cat > /etc/systemd/system/mtpr-zapret2.service << EOF
[Unit]
Description=MTProto V4 Fix (Zapret2)
After=network.target

[Service]
Type=simple
ExecStart=/usr/local/sbin/mtpr-v4-start.sh
Restart=always

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable mtpr-zapret2.service
    systemctl start mtpr-zapret2.service
    
    progress_bar 7 "Развертывание Zapret2, настройка NFQWS и активной десинхронизации"
}

# Основное меню
show_logo
echo -e "${BOLD}Выберите действие:${NC}"
echo -e "${GREEN}[1]${NC} Установить Fix V3 (IPTables + u32) - ${BOLD}Рекомендуется${NC}"
echo -e "${CYAN}[2]${NC} Установить Fix V4 (Zapret2) - ${YELLOW}Тестовый (быстрый)${NC}"
echo -e "${RED}[3]${NC} Откатить все изменения (Rollback)"
echo -e "${WHITE}[0] Выход${NC}"
echo -en "\n${BOLD}Ваш выбор:${NC} "
read choice

case $choice in
    1)
        echo -en "${BOLD}Введите порты через запятую (Enter для 443,6443):${NC} "
        read ports
        [ -z "$ports" ] && ports="443,6443"
        rollback
        install_v3 "$ports"
        ;;
    2)
        echo -en "${BOLD}Введите порты через запятую (Enter для 443,6443):${NC} "
        read ports
        [ -z "$ports" ] && ports="443,6443"
        rollback
        install_v4 "$ports"
        ;;
    3)
        rollback
        ;;
    0)
        exit 0
        ;;
    *)
        echo -e "${RED}Неверный выбор${NC}"
        ;;
esac

echo -e "\n${PURPLE}TetrixUno Fix — Настройка завершена!${NC}"
echo -e "${CYAN}========================================${NC}"
echo -e "${WHITE}  GitHub: github.com/TETRIX8/MTProxyFix ${NC}"
echo -e "${CYAN}========================================${NC}"
