#!/bin/sh
# Run as root inside the pricefeed container, from the folder holding these files.
set -e
apt-get install -y --no-install-recommends python3 ca-certificates
id pricefeed >/dev/null 2>&1 || useradd --system --home /var/lib/pricefeed --shell /usr/sbin/nologin pricefeed
install -d -o pricefeed -g pricefeed /var/lib/pricefeed /srv/pricefeed
install -D -m 755 pricefeed.py /opt/pricefeed/pricefeed.py
[ -f /etc/pricefeed.env ] || install -m 644 pricefeed.env /etc/pricefeed.env
install -m 644 pricefeed.service pricefeed.timer pricefeed-http.service /etc/systemd/system/
systemctl daemon-reload
systemctl start pricefeed.service
systemctl enable --now pricefeed.timer pricefeed-http.service
systemctl --no-pager status pricefeed.service pricefeed-http.service | head -20
cat /srv/pricefeed/status.json
