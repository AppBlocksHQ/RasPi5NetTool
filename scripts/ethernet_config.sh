#!/bin/bash -m

# Handle Ctrl+C gracefully
trap 'echo -e "\r\nEthernet configuration canceled. Returning to main menu...\r\n"; exit 0' SIGINT

#---CONSTANTS
AUTO="auto"
DONE="DONE"
NIC_TYPE="ethernet"
NIC_NAME="eth0"
STATIC_CONFIG_NAME="eth0-persistent"
DHCP_CONFIG_NAME="eth0-dhcp"
SYSTEMCONNECTIONS_DIR="/etc/NetworkManager/system-connections"

INPUT_STATIC_IP="Enter STATIC-IP (e.g., 192.168.1.100/24)"
INPUT_GATEWAY="Enter Gateway IP (e.g., 192.168.1.1)"
INPUT_DNS="Enter DNS IP (e.g., 8.8.8.8)"
INPUT_METRIC="Enter Metric value"

#---VARIABLES
networkConfigIsChanged=false

#---FUNCTIONS
checkIfRootOrSudoer() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "***[DENIED]: This script must be run as root or with sudo."
        exit 1
    fi
}

validateIpAddress() {
    local ip=$1
    if [[ -z $ip ]]; then
        echo "***[ERROR]: IP address cannot be empty" >&2
        return 1
    fi
    local ip_part=${ip%/*}
    local mask_part=${ip#*/}
    if [[ $ip_part == "0.0.0.0" ]]; then
        echo "***[ERROR]: IP cannot be 0.0.0.0" >&2
        return 1
    fi
    if [[ ! $ip_part =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        echo "***[ERROR]: Invalid IP format" >&2
        return 1
    fi
    IFS='.' read -r a b c d <<< "$ip_part"
    if (( d == 0 || d == 255 )); then
        echo "***[ERROR]: Last octet cannot be 0 or 255" >&2
        return 1
    fi
    for oct in $a $b $c $d; do
        (( oct>=0 && oct<=255 )) || { echo "***[ERROR]: IP octet $oct invalid"; return 1; }
    done
    if ! [[ $mask_part =~ ^[0-9]+$ ]] || (( mask_part < 0 || mask_part > 32 )); then
        echo "***[ERROR]: Invalid subnet mask"
        return 1
    fi
}

validateSimpleIpAddress() {
    local ip=$1
    if [[ -z $ip ]]; then
        echo "***[ERROR]: IP cannot be empty" >&2
        return 1
    fi
    if [[ ! $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        echo "***[ERROR]: Invalid IP format"
        return 1
    fi
    IFS='.' read -r a b c d <<< "$ip"
    if (( d == 0 || d == 255 )); then
        echo "***[ERROR]: Last octet cannot be 0 or 255" >&2
        return 1
    fi
    for oct in $a $b $c $d; do
        (( oct>=0 && oct<=255 )) || { echo "***[ERROR]: IP octet $oct invalid"; return 1; }
    done
}

validateNumeric() {
    local num=$1
    [[ $num =~ ^[0-9]+$ ]] || { echo "***[ERROR]: Must be a number"; return 1; }
}

getValidInput() {
    local prompt=$1
    local func=$2
    local val
    while true; do
        read -e -p "$prompt: " val
        $func "$val" && break
    done
    echo "$val"
}

disableStopUserConfigService() {
    if systemctl is-active --quiet userconfig.service; then
        echo "---[STATUS]: Stopping userconfig.service..."
        systemctl stop userconfig.service
    fi
    if systemctl is-enabled --quiet userconfig.service; then
        echo "---[STATUS]: Disabling userconfig.service..."
        systemctl disable userconfig.service
    fi
}

showCurrentNmcliConfig() {
    echo "---------------------------------------------------------------------"
    echo "Current Nmcli Connection Info"
    echo "---------------------------------------------------------------------"
    nmcli connection show
    echo "---------------------------------------------------------------------"
}

showNetworkInfo() {
    echo "---------------------------------------------------------------------"
    echo "Network Info for ${NIC_NAME}"
    echo "---------------------------------------------------------------------"
    ifconfig ${NIC_NAME}
    echo "---------------------------------------------------------------------"
}

rebootDevice() {
    local answer
    while [[ ! "$answer" =~ ^[yn]$ ]]; do
        read -e -p "Reboot now? (y/n): " answer
    done
    if [[ "$answer" == "y" ]]; then
        echo "---[STATUS]: System will reboot now..."
        sleep 2
        reboot
    else
        echo "---[INFO]: Please reboot manually later."
    fi
}

createOrActivateStaticConnection() {
    local static_ips=()
    local gateway dns metric

    echo "---[INFO]: You can add multiple IPs. Type DONE when finished."
    while true; do
        read -e -p "${INPUT_STATIC_IP} ('${DONE}' to finish): " ip_input
        [[ "$ip_input" == "$DONE" ]] && break
        validateIpAddress "$ip_input" && static_ips+=("$ip_input")
    done

    if [[ ${#static_ips[@]} -eq 0 ]]; then
        echo "***[INFO]: No static IPs configured, leaving DHCP active."
        return
    fi

    gateway=$(getValidInput "${INPUT_GATEWAY}" validateSimpleIpAddress)
    dns=$(getValidInput "${INPUT_DNS}" validateSimpleIpAddress)
    metric=$(getValidInput "${INPUT_METRIC}" validateNumeric)

    # Delete old DHCP connection if exists
    if nmcli connection show "$DHCP_CONFIG_NAME" &>/dev/null; then
        nmcli connection delete "$DHCP_CONFIG_NAME"
    fi

    # Delete old static connection if exists
    if nmcli connection show "$STATIC_CONFIG_NAME" &>/dev/null; then
        nmcli connection delete "$STATIC_CONFIG_NAME"
    fi

    # Create new static connection
    nmcli connection add type ethernet con-name "$STATIC_CONFIG_NAME" ifname "$NIC_NAME" ipv4.method manual \
        ipv4.addresses "$(IFS=,; echo "${static_ips[*]}")" \
        ipv4.gateway "$gateway" ipv4.dns "$dns" ipv4.route-metric "$metric" ipv6.method auto &>/dev/null
    networkConfigIsChanged=true

    # Activate
    nmcli connection up "$STATIC_CONFIG_NAME" &>/dev/null
}

createOrActivateDhcpConnection() {
    echo "---[INFO]: Switching eth0 to DHCP..."

    # Delete old static connection if exists
    if nmcli connection show "$STATIC_CONFIG_NAME" &>/dev/null; then
        nmcli connection delete "$STATIC_CONFIG_NAME"
        networkConfigIsChanged=true
    fi

    # Delete old DHCP connection if exists
    if nmcli connection show "$DHCP_CONFIG_NAME" &>/dev/null; then
        nmcli connection delete "$DHCP_CONFIG_NAME"
    fi

    # Create new DHCP connection
    nmcli connection add type ethernet con-name "$DHCP_CONFIG_NAME" ifname "$NIC_NAME" ipv4.method auto ipv6.method auto &>/dev/null

    # Activate
    nmcli connection up "$DHCP_CONFIG_NAME" &>/dev/null
}

configureEthernet() {
    echo "---[STATUS]: Starting Ethernet Configuration..."
    showCurrentNmcliConfig
    showNetworkInfo

    read -p "Configure STATIC-IP for eth0? (y/n): " answer
    if [[ "${answer,,}" == "y" ]]; then
        createOrActivateStaticConnection
    else
        createOrActivateDhcpConnection
    fi

    showCurrentNmcliConfig
    showNetworkInfo

    if [[ "$networkConfigIsChanged" == true ]]; then
        rebootDevice
    fi
}

#---MAIN
main() {
    checkIfRootOrSudoer
    disableStopUserConfigService
    configureEthernet
}

main
