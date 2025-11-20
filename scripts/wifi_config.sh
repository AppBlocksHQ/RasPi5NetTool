#!/bin/bash -m

# Handle Ctrl+C gracefully
trap 'echo -e "\r\nWiFi configuration canceled. Returning to main menu...\r\n"; exit 0' SIGINT

#---CONSTANTS
AUTO="auto"
MANUAL="manual"
DONE="DONE"
NIC_NAME="wlan0"
NEWCONFIG="wlan0-persistent"
NEWCONFIGNAME="${NEWCONFIG}.nmconnection"
SYSTEMCONNECTIONS_DIR="/etc/NetworkManager/system-connections"
SECURITY_TYPE="wpa-psk"
INPUT_STATIC_IP="Enter STATIC-IP (e.g., 192.168.1.100/24)"
INPUT_GATEWAY="Enter Gateway IP (e.g., 192.168.1.1)"
INPUT_DNS="Enter DNS IP (e.g., 8.8.8.8)"
INPUT_METRIC="Enter Metric value"
INPUT_SSID="Enter WiFi SSID"
INPUT_PASSPHRASE="Enter WiFi Passphrase"

#---VARIABLES
currConfig=""
newConfigFileIsCreated=false
networkConfigIsChanged=false

#---FUNCTIONS
checkIfRootOrSudoer() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "***[DENIED]: This script must be run as root or with sudo."
        exit 1
    fi
}

getValidInput() {
    local prompt=$1
    local validator=$2
    local val
    while true; do
        read -e -p "$prompt: " val
        $validator "$val" && break
    done
    echo "$val"
}

validateSSID() {
    local ssid=$1
    [[ -n "$ssid" && ${#ssid} -le 32 ]]
}

validatePassphrase() {
    local pass=$1
    [[ -n "$pass" && ${#pass} -ge 8 && ${#pass} -le 63 ]]
}

validateIpAddress() {
    local ip=$1
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]]
}

validateSimpleIpAddress() {
    local ip=$1
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
}

validateNumeric() {
    local num=$1
    [[ "$num" =~ ^[0-9]+$ ]]
}

disableStopUserConfigService() {
    if systemctl is-active --quiet userconfig.service; then
        systemctl stop userconfig.service
    fi
    if systemctl is-enabled --quiet userconfig.service; then
        systemctl disable userconfig.service
    fi
}

showCurrentNmcliConfig() {
    echo "---- Nmcli Connection Info ----"
    nmcli connection show
}

cleanUpExistingConfig() {
    echo "---[STATUS]: Removing old WiFi configurations..."
    nmcli connection show | grep "$NIC_NAME" | awk '{print $1}' | while read -r c; do
        nmcli connection delete "$c"
    done
    # Remove leftover .nmconnection files
    rm -f "${SYSTEMCONNECTIONS_DIR}/${NIC_NAME}"*.nmconnection
}

createOrActivateWifi() {
    showCurrentNmcliConfig

    read -p "Do you want to connect via DHCP? (y/n): " dhcp_answer
    if [[ "${dhcp_answer,,}" == "y" ]]; then
        cleanUpExistingConfig
        # Create DHCP WiFi connection
        read -p "Enter SSID: " ssid
        read -s -p "Enter Passphrase: " pass
        echo
        nmcli connection add type wifi con-name "$NEWCONFIG" ifname "$NIC_NAME" ssid "$ssid" \
            wifi-sec.key-mgmt "$SECURITY_TYPE" wifi-sec.psk "$pass" ipv4.method "$AUTO" ipv6.method "$AUTO"
        nmcli connection up "$NEWCONFIG"
        networkConfigIsChanged=true
        return
    fi

    # Static IP path
    ssid=$(getValidInput "$INPUT_SSID" validateSSID)
    pass=$(getValidInput "$INPUT_PASSPHRASE" validatePassphrase)

    local static_ips=()
    echo "Enter one or more static IPs (type DONE to finish):"
    while true; do
        read -e -p "$INPUT_STATIC_IP ('$DONE' to finish): " ip
        [[ "$ip" == "$DONE" ]] && break
        validateIpAddress "$ip" && static_ips+=("$ip")
    done
    gateway=$(getValidInput "$INPUT_GATEWAY" validateSimpleIpAddress)
    dns=$(getValidInput "$INPUT_DNS" validateSimpleIpAddress)
    metric=$(getValidInput "$INPUT_METRIC" validateNumeric)

    cleanUpExistingConfig
    nmcli connection add type wifi con-name "$NEWCONFIG" ifname "$NIC_NAME" ssid "$ssid" \
        wifi-sec.key-mgmt "$SECURITY_TYPE" wifi-sec.psk "$pass" \
        ipv4.method manual ipv4.addresses "$(IFS=,; echo "${static_ips[*]}")" \
        ipv4.gateway "$gateway" ipv4.dns "$dns" ipv4.route-metric "$metric" ipv6.method auto

    nmcli connection up "$NEWCONFIG"
    networkConfigIsChanged=true
}

rebootDevice() {
    read -p "Reboot now to apply changes? (y/n): " answer
    [[ "${answer,,}" == "y" ]] && reboot
}

main() {
    checkIfRootOrSudoer
    disableStopUserConfigService
    createOrActivateWifi
    showCurrentNmcliConfig
    [[ "$networkConfigIsChanged" == true ]] && rebootDevice
}

main
