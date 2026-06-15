#!/bin/bash

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}  AmneziaWG VPS Setup Script${NC}"
echo -e "${GREEN}========================================${NC}"

# Проверка прав root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Этот скрипт должен запускаться от root${NC}" 
   exit 1
fi

# Определение ОС
if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS=$ID
    VERSION=$VERSION_ID
else
    echo -e "${RED}Не удалось определить ОС${NC}"
    exit 1
fi

echo -e "${YELLOW}Обнаружена ОС: $OS $VERSION${NC}"

# Установка AmneziaWG
install_amneziawg() {
    echo -e "${YELLOW}Установка AmneziaWG...${NC}"
    
    if [[ "$OS" == "ubuntu" ]]; then
        # Ubuntu
        apt-get update
        apt-get install -y software-properties-common
        add-apt-repository -y ppa:amneziavpn/ppa
        apt-get update
        apt-get install -y amneziawg iptables resolvconf
        
    elif [[ "$OS" == "debian" ]]; then
        # Debian
        apt-get update
        apt-get install -y curl sudo
        echo "deb http://deb.debian.org/debian $VERSION-backports main" | tee /etc/apt/sources.list.d/backports.list
        apt-get update
        apt-get install -y -t $VERSION-backports amneziawg iptables resolvconf
        
    elif [[ "$OS" == "centos" || "$OS" == "rhel" || "$OS" == "rocky" || "$OS" == "almalinux" ]]; then
        # CentOS/RHEL/Rocky/AlmaLinux
        yum install -y epel-release
        yum install -y wireguard-tools iptables
        # Для AmneziaWG на CentOS нужно собрать из исходников или использовать docker
        echo -e "${RED}AmneziaWG не в репозиториях CentOS. Использую обычный WireGuard с обфускацией через udp2raw${NC}"
        echo -e "${YELLOW}Установка WireGuard...${NC}"
        yum install -y wireguard-tools
        USE_UDP2RAW=true
    else
        echo -e "${RED}Неподдерживаемая ОС${NC}"
        exit 1
    fi
}

# Включение IP forwarding
enable_ip_forward() {
    echo -e "${YELLOW}Включение IP forwarding...${NC}"
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
    echo "net.ipv6.conf.all.forwarding=1" >> /sysctl.conf
    sysctl -p
}

# Генерация ключей
generate_keys() {
    echo -e "${YELLOW}Генерация ключей...${NC}"
    mkdir -p /etc/amneziawg
    cd /etc/amneziawg
    
    SERVER_PRIV_KEY=$(awg genkey)
    SERVER_PUB_KEY=$(echo $SERVER_PRIV_KEY | awg pubkey)
    
    CLIENT_PRIV_KEY=$(awg genkey)
    CLIENT_PUB_KEY=$(echo $CLIENT_PRIV_KEY | awg pubkey)
    
    # Сохраняем ключи для клиента
    cat > /root/client-keys.txt << EOF
=== КЛЮЧИ ДЛЯ КЛИЕНТА ===
[Interface]
PrivateKey = $CLIENT_PRIV_KEY
Address = 10.9.0.2/32
DNS = 1.1.1.1, 8.8.8.8
MTU = 1420
Jc = 3
Jmin = 40
Jmax = 70
S1 = 56
S2 = 56
H1 = 10
H2 = 41
H3 = 30
H4 = 30

[Peer]
PublicKey = $SERVER_PUB_KEY
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = $(curl -s ifconfig.me):19302
PersistentKeepalive = 25

=== Сохраните эти ключи! ===
EOF
    
    echo -e "${GREEN}Ключи сохранены в /root/client-keys.txt${NC}"
}

# Создание конфига сервера
create_server_config() {
    echo -e "${YELLOW}Создание конфига сервера...${NC}"
    
    # Определяем основной сетевой интерфейс
    MAIN_INTERFACE=$(ip route | grep default | awk '{print $5}' | head -1)
    
    cat > /etc/amneziawg/awg0.conf << EOF
[Interface]
PrivateKey = $SERVER_PRIV_KEY
Address = 10.9.0.1/24
ListenPort = 19302

# Параметры обфускации AmneziaWG
Jc = 3
Jmin = 40
Jmax = 70
S1 = 56
S2 = 56
H1 = 10
H2 = 41
H3 = 30
H4 = 30

# NAT и forwarding
PostUp = iptables -A FORWARD -i awg0 -j ACCEPT
PostUp = iptables -t nat -A POSTROUTING -o $MAIN_INTERFACE -j MASQUERADE
PostUp = sysctl -w net.ipv4.ip_forward=1

PostDown = iptables -D FORWARD -i awg0 -j ACCEPT
PostDown = iptables -t nat -D POSTROUTING -o $MAIN_INTERFACE -j MASQUERADE

[Peer]
PublicKey = $CLIENT_PUB_KEY
AllowedIPs = 10.9.0.2/32
EOF
}

# Настройка firewall (UFW или iptables)
setup_firewall() {
    echo -e "${YELLOW}Настройка firewall...${NC}"
    
    # Открываем порт 19302 UDP
    if command -v ufw &> /dev/null; then
        ufw allow 19302/udp
        ufw allow 22/tcp
        echo -e "${GREEN}UFW настроен${NC}"
    else
        iptables -A INPUT -p udp --dport 19302 -j ACCEPT
        iptables -A INPUT -p tcp --dport 22 -j ACCEPT
        # Сохраняем правила
        if command -v iptables-save &> /dev/null; then
            iptables-save > /etc/iptables/rules.v4
        fi
        echo -e "${GREEN}iptables настроен${NC}"
    fi
}

# Запуск сервиса
start_service() {
    echo -e "${YELLOW}Запуск AmneziaWG...${NC}"
    
    systemctl enable awg-quick@awg0
    systemctl start awg-quick@awg0
    
    if systemctl is-active --quiet awg-quick@awg0; then
        echo -e "${GREEN}AmneziaWG успешно запущен!${NC}"
    else
        echo -e "${RED}Ошибка запуска AmneziaWG${NC}"
        journalctl -u awg-quick@awg0 -n 20
        exit 1
    fi
}

# Дополнительная защита от DPI
setup_extra_protection() {
    if [[ "$USE_UDP2RAW" == "true" ]]; then
        echo -e "${YELLOW}Установка udp2raw для дополнительной защиты...${NC}"
        
        cd /opt
        wget https://github.com/wangyu-/udp2raw-tunnel/releases/download/20230206.0/udp2raw_binaries.tar.gz
        tar xzf udp2raw_binaries.tar.gz
        mv udp2raw_amd64 /usr/local/bin/udp2raw
        chmod +x /usr/local/bin/udp2raw
        
        # Создаем systemd сервис для udp2raw
        cat > /etc/systemd/system/udp2raw.service << EOF
[Unit]
Description=udp2raw tunnel
After=network.target

[Service]
Type=simple
ExecStart=/usr/local/bin/udp2raw -s -l 0.0.0.0:19303 -r 127.0.0.1:19302 -k "your_password_here" --raw-mode faketcp
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
        
        systemctl enable udp2raw
        systemctl start udp2raw
        
        # Обновляем клиентский конфиг для работы через udp2raw
        sed -i 's/Endpoint = .*/Endpoint = $(curl -s ifconfig.me):19303/' /root/client-keys.txt
        echo -e "${GREEN}udp2raw настроен. Используйте порт 19303 в клиенте${NC}"
    fi
}

# Информация для клиента
show_client_info() {
    echo -e "\n${GREEN}========================================${NC}"
    echo -e "${GREEN}  НАСТРОЙКА ЗАВЕРШЕНА!${NC}"
    echo -e "${GREEN}========================================${NC}"
    echo -e "${YELLOW}Клиентский конфиг сохранен в: /root/client-keys.txt${NC}"
    echo -e "${YELLOW}Скопируйте его на свой компьютер${NC}"
    echo -e "\n${GREEN}Пример конфига для клиента:${NC}"
    cat /root/client-keys.txt
    echo -e "\n${YELLOW}Не забудьте настроить клиентскую часть на вашем компьютере${NC}"
}

# Основной процесс
main() {
    install_amneziawg
    enable_ip_forward
    generate_keys
    create_server_config
    setup_firewall
    start_service
    setup_extra_protection
    show_client_info
}

main
