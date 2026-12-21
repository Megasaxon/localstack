  : > c.yml
    printf '%s\n' 'services:' >> c.yml
    printf '%s\n' '  app:' >> c.yml
    printf '%s\n' '    ports: !reset []' >> c.yml
    printf '%s\n' '    networks:' >> c.yml
    printf '%s\n' '      default: {}' >> c.yml
    printf '%s\n' '      main_vlan:' >> c.yml
    printf '%s\n' '        ipv4_address: 10.10.10.162' >> c.yml
    printf '%s\n' 'networks:' >> c.yml
    printf '%s\n' '  main_vlan:' >> c.yml
    printf '%s\n' '    external: true' >> c.yml
    mv c.yml compose.override.yaml
    cat compose.override.yaml
