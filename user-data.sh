#!/bin/bash

set -Eeuo pipefail

exec > >(tee -a /var/log/nginx-bootstrap.log) 2>&1

echo "Starting Ubuntu bootstrap..."

apt-get update -y

apt-get install -y nginx

cat > /var/www/html/index.html <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>My AWS EC2 Website</title>

    <style>
        body {
            font-family: Arial, sans-serif;
            background: #f1f5f9;
            display: flex;
            align-items: center;
            justify-content: center;
            min-height: 100vh;
            margin: 0;
        }

        .card {
            background: white;
            padding: 40px;
            border-radius: 12px;
            text-align: center;
            box-shadow: 0 5px 20px rgba(0,0,0,.1);
        }

        h1 { color: #2563eb; }
        p { color: #475569; }
    </style>
</head>

<body>
    <div class="card">
        <h1>Hello from AWS EC2!</h1>
        <p>Nginx was installed automatically.</p>
        <p>Ubuntu 24.04 + AWS + Bash scripting</p>
        <p>Region: ap-southeast-2</p>
    </div>
</body>
</html>
HTML

nginx -t

systemctl enable nginx
systemctl start nginx

systemctl is-active nginx

echo "Nginx bootstrap completed."
