#!/bin/bash

# Цвета для оформления
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Красивый вывод tetrixuno fix с символом W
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

# Проверка на root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}[!] Этот скрипт должен быть запущен от имени root${NC}" 
   exit 1
fi

echo -e "${YELLOW}[*] Начинаю настройку фильтрации трафика (Fix V3)...${NC}"

# Установка необходимых пакетов
echo -e "${BLUE}[1/5] Установка зависимостей...${NC}"
apt update -y > /dev/null 2>&1
apt install -y iptables iptables-persistent netfilter-persistent > /dev/null 2>&1

# Определение порта SSH
echo -e "${BLUE}[2/5] Настройка исключений для SSH...${NC}"
SSH_PORT=$(sshd -T 2>/dev/null | grep '^port ' | awk '{print $2}' || echo 22)
iptables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT

# Настройка цепочки MTPR_SYNFIX
echo -e "${BLUE}[3/5] Создание правил фильтрации...${NC}"
iptables -N MTPR_SYNFIX 2>/dev/null || true
iptables -F MTPR_SYNFIX
iptables -D INPUT -j MTPR_SYNFIX 2>/dev/null || true
iptables -I INPUT 2 -j MTPR_SYNFIX

# Маркировка iOS в mangle
iptables -t mangle -F PREROUTING 2>/dev/null || true
iptables -t mangle -A PREROUTING \
    -m u32 --u32 "32 & 0x00FFFFFF = 0x0002FFFF && 40 & 0xFF000000 = 0x02000000 && 44 & 0xFFFF0000 = 0x01030000 && 48 & 0xFFFFFF00 = 0x01010800 && 60 & 0xFFFFFFFF = 0x04020000" \
    -j MARK --set-mark 0x400

# Правила для портов 443 и 6443
for port in 443 6443; do
    # iOS без лимитов
    iptables -A MTPR_SYNFIX -p tcp --dport $port --syn -m mark --mark 0x400 -j ACCEPT
    # Остальные с лимитом 1.1 сек (54/minute)
    iptables -A MTPR_SYNFIX -p tcp --dport $port --syn \
        -m hashlimit \
        --hashlimit-name "mtp_$port" \
        --hashlimit-mode srcip \
        --hashlimit-upto 54/minute \
        --hashlimit-burst 1 \
        --hashlimit-htable-expire 60000 \
        --hashlimit-htable-size 32768 \
        -j ACCEPT
    # Сброс лишних соединений
    iptables -A MTPR_SYNFIX -p tcp --dport $port --syn -j REJECT --reject-with tcp-reset
done

iptables -A MTPR_SYNFIX -j RETURN

# Сохранение правил
echo -e "${BLUE}[4/5] Сохранение правил iptables...${NC}"
netfilter-persistent save > /dev/null 2>&1

echo -e "${GREEN}[5/5] Настройка завершена успешно!${NC}"
echo -e "${CYAN}----------------------------------------${NC}"
echo -e "${WHITE}Прокси теперь защищен от детектирования ТСПУ.${NC}"
echo -e "${WHITE}iOS устройства работают без ограничений.${NC}"
echo -e "${CYAN}----------------------------------------${NC}"
echo -e "${PURPLE}Enjoy your privacy with TetrixUno Fix!${NC}"
