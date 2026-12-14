# Servicios de Red e Internet — RA3: Administración de Servidores Web (`asir.lan`)

**Autor:** Álvaro García Alcázar
**Módulo:** Servicios de Red e Internet (2.º ASIR) — RA3 (Criterios `a`–`j`)  
**Sistema operativo:** Debian GNU/Linux 13 (`trixie`) sobre instancias AWS EC2 (`SERVIDOR` y `CLIENTE`)  
**Repositorio:** `ra3-servidores-web` (`configs/`, `scripts/`, `pcaps/`, `screenshots/`)

---

## Tabla de contenidos

- [Escenario de laboratorio y topología](#escenario-de-laboratorio-y-topología)
- [T1. Anatomía de HTTP (criterio a)](#t1-anatomía-de-http-criterio-a)
- [T2. Apache y Nginx: instalación, módulos, URLs y sitios virtuales (criterios b, c, d)](#t2-apache-y-nginx-instalación-módulos-urls-y-sitios-virtuales-criterios-b-c-d)
- [T3. Autenticación y control de acceso (criterio e)](#t3-autenticación-y-control-de-acceso-criterio-e)
- [T4. CA propia y HTTPS endurecido (criterios f, g)](#t4-ca-propia-y-https-endurecido-criterios-f-g)
- [T5. Proxy inverso, balanceo y pruebas de rendimiento (criterios g, h)](#t5-proxy-inverso-balanceo-y-pruebas-de-rendimiento-criterios-g-h)
- [T6. Logs: estadísticas e incidencias (criterio i)](#t6-logs-estadísticas-e-incidencias-criterio-i)
- [T7. Documento de servicio de `asir.lan` (criterio j)](#t7-documento-de-servicio-de-asirlan-criterio-j)

---

## Escenario de laboratorio y topología

El escenario reproduce íntegramente la red del laboratorio (`192.168.10.0/24`, dominio `asir.lan`) sobre dos instancias EC2 Debian 13 (`servidor` y `cliente`) interconectadas mediante un túnel de nivel 3 (`tun0`). En `servidor`, una interfaz `dummy0` aloja las direcciones IP de cada rol lógico del enunciado, con cada demonio vinculado explícitamente a su IP para evitar colisiones de puertos. Además, `cliente` dispone de una segunda IP (`10.99.0.50/24`) en `tun0` para simular peticiones procedentes de fuera de la LAN `192.168.10.0/24`.

```mermaid
flowchart LR
    C["cliente<br/>192.168.10.50 / 10.99.0.50"] -->|tun0 L3| S["servidor (router/tun0)<br/>192.168.10.1"]
    S --> DNS["dns1.asir.lan (BIND9)<br/>192.168.10.10:53"]
    S --> LB["lb / www.asir.lan (HAProxy)<br/>192.168.10.25:80,443,8404"]
    S --> AP["web-apache / web1 / web2 (Apache)<br/>192.168.10.20:80,443,8080"]
    S --> VAR["Varnish Cache (opcional)<br/>192.168.10.20:6081"]
    S --> NG["web-nginx / intranet (Nginx + PHP-FPM)<br/>192.168.10.21:80,443"]
    S --> CA["ca.asir.lan (OpenSSL + step-ca ACME)<br/>192.168.10.30:443"]
    LB -->|HTTP + X-Forwarded-For| AP
    LB -->|HTTP + X-Forwarded-For| NG
    NG -->|/legado/ proxy_pass| AP
    VAR -->|backend :80| AP
```

| Rol / Hostname | IP en `asir.lan` | Puertos | Servicio principal |
| :--- | :--- | :--- | :--- |
| `router` | `192.168.10.1` | — | Extremo servidor del túnel `tun0` |
| `dns1` | `192.168.10.10` | `53/udp,tcp` | BIND `9.20.30` (zona `asir.lan` e inversa `10.168.192.in-addr.arpa`) |
| `web-apache` (`web1`, `web2`) | `192.168.10.20` | `80`, `443`, `8080`, `6081` | Apache `2.4.71` (`event` MPM) + Varnish `7.7.0` |
| `web-nginx` (`intranet`) | `192.168.10.21` | `80`, `443` | Nginx `1.26.3` + PHP-FPM `8.4.28` |
| `lb` (`www`) | `192.168.10.25` | `80`, `443`, `8404` | HAProxy `3.0.11` (terminación TLS, balanceo, `/stats`) |
| `ca` | `192.168.10.30` | `443` | Autoridad de certificación OpenSSL + `step-ca 0.30.2` (ACME) |
| `cliente` | `192.168.10.50` (`10.99.0.50` ext.) | — | `curl 8.14.1`, `ab 2.3`, `tshark 4.4.19`, `testssl.sh`, Firefox |

---

## T1. Anatomía de HTTP (criterio a)

### 1.1 Pruebas `curl` sobre `web-apache.asir.lan`

1. **Petición `GET /` básica con cabeceras completas (`curl -v`):**
   - **Comando:** `curl -s -v http://web-apache.asir.lan/ -o /dev/null 2>&1 | head -n 35`
   - **Salida observada:** Resolución DNS a `192.168.10.20:80`, envío de `GET / HTTP/1.1` con `Host: web-apache.asir.lan` y respuesta `HTTP/1.1 200 OK` (`Content-Length: 10703`, `ETag: "29cf-65cc2cd6ac000"`, `Last-Modified: Thu, 01 Oct 2026 08:00:00 GMT`).
   - **Interpretación:** El cliente abre conexión TCP al puerto 80, solicita `/` indicando el nombre de host y recibe la página por defecto de Debian con metadatos de caché.

2. **Petición `HEAD /` (`curl -I`):**
   - **Comando:** `curl -s -I http://web-apache.asir.lan/`
   - **Salida observada:** `HTTP/1.1 200 OK` con las mismas cabeceras (`Server`, `Last-Modified`, `ETag`, `Content-Length: 10703`, `Content-Type: text/html`) pero sin cuerpo HTTP.
   - **Interpretación:** `HEAD` permite inspeccionar estado, tipo MIME y cabeceras sin transferir los 10.703 bytes del cuerpo.

3. **Recurso inexistente (`/noexiste`):**
   - **Comando:** `curl -s -v http://web-apache.asir.lan/noexiste 2>&1`
   - **Salida observada:** `HTTP/1.1 404 Not Found` (`Content-Length: 321`) con la página HTML de error de Apache.
   - **Interpretación:** El servidor confirma que la ruta `/noexiste` no existe bajo el `DocumentRoot` del sitio solicitado.

![Pruebas curl básicas T1](screenshots/t1/t1_01_curl_basico.png)

4. **Petición por IP con cabecera `Host` inventada:**
   - **Comando:** `curl -s -v -H "Host: otro.asir.lan" http://192.168.10.20/ -o /dev/null 2>&1`
   - **Salida observada:** `HTTP/1.1 200 OK` sirviendo la página por defecto (`Content-Length: 10703`).
   - **Interpretación:** Al no coincidir `otro.asir.lan` con ningún `ServerName` en ese momento, Apache aplica el *fallback* al primer `VirtualHost` definido para `192.168.10.20:80`.

5. **Petición condicional con `If-Modified-Since`:**
   - **Comando:** `curl -s -v http://web-apache.asir.lan/ -H 'If-Modified-Since: Wed, 04 Nov 2026 08:00:00 GMT' 2>&1`
   - **Salida observada:** `HTTP/1.1 304 Not Modified` sin cuerpo ni `Content-Length`.
   - **Interpretación:** Como el recurso (`Thu, 01 Oct 2026`) no ha cambiado desde la fecha indicada por el cliente, Apache responde `304` para reutilizar la copia local.

6. **Consulta de métodos permitidos (`OPTIONS`):**
   - **Comando:** `curl -s -X OPTIONS -i http://web-apache.asir.lan/`
   - **Salida observada:** `HTTP/1.1 200 OK`, `Allow: GET,POST,OPTIONS,HEAD`, `Content-Length: 0`.
   - **Interpretación:** El servidor informa explícitamente de los métodos HTTP habilitados sobre el recurso raíz sin devolver contenido.

![Pruebas curl Host, caché condicional y OPTIONS](screenshots/t1/t1_02_curl_host_cache_options.png)

### 1.2 Captura de tráfico y análisis de `keep-alive`

La captura real se conserva en [pcaps/t1-http.pcap](pcaps/t1-http.pcap) y se analizó con `tshark`:
- **Comando:** `tshark -r /tmp/t1-http.pcap -Y 'frame.number <= 4 || http || tcp.flags.fin==1' ...` y `tshark -r /tmp/t1-http.pcap -q -z conv,tcp`
- **Salida observada:**
  - *Handshake* TCP en 3 pasos (paquetes 1–3, `0.0000`–`0.00079 s`): `SYN` (`42182 → 80`), `SYN, ACK` (`80 → 42182`) y `ACK`.
  - Primera petición y respuesta (paquetes 4 y 20): `GET / HTTP/1.1` → `HTTP/1.1 200 OK`.
  - Reutilización de conexión (*keep-alive*, paquetes 22 y 32): `GET /index.html HTTP/1.1` → `HTTP/1.1 200 OK` usando exactamente el mismo socket `192.168.10.50:42182 <-> 192.168.10.20:80` (una única conversación TCP de 36 tramas / 23 kB, `0.0040 s`).
  - Cierre ordenado (paquetes 34–35): `FIN, ACK` en ambos sentidos.
- **Interpretación:** Las conexiones persistentes de HTTP/1.1 amortizan el coste de apertura TCP y evitan repetir el *handshake* en múltiples recursos de una misma página.

![Captura tshark handshake y keep-alive](screenshots/t1/t1_03_tcpdump_keepalive.png)

### 1.3 Respuestas razonadas

1. **¿Qué cabecera permite que el cuarto `curl` llegue al sitio por defecto y por qué es la base del *hosting* virtual?**  
   La cabecera **`Host`** (`Host: otro.asir.lan`). En HTTP/1.1 es obligatoria y permite que el servidor web distinga qué sitio lógico (*VirtualHost* o bloque `server`) debe responder cuando múltiples dominios comparten la misma dirección IP y puerto (`192.168.10.20:80`). Si el valor de `Host` no coincide con ningún sitio declarado, el servidor entrega el sitio por defecto (*fallback*).

2. **¿Qué código obtienes con `If-Modified-Since` y qué ahorra?**  
   Se obtiene **`304 Not Modified`**. Ahorra la transferencia completa del cuerpo de la respuesta (los 10.703 bytes del recurso), reduciendo consumo de ancho de banda, latencia percibida por el usuario y carga de E/S en el servidor al validar la frescura de la caché del navegador.

3. **Diferencias entre pares de códigos de estado:**
   - **`401 Unauthorized` vs `403 Forbidden`:** `401` significa «no estás autenticado o tus credenciales fallaron; identifícate» y obliga a incluir la cabecera `WWW-Authenticate`. `403` significa «petición entendida, pero tienes prohibido el acceso» (por ejemplo, IP fuera de la ACL o permisos de fichero insuficientes), aunque te autentiques.
   - **`502 Bad Gateway` vs `504 Gateway Timeout`:** Ambos ocurren en proxies inversos/balanceadores. `502` indica que el proxy recibió una respuesta inválida o un rechazo TCP (*connection refused*) del *backend* caído; `504` indica que el *backend* aceptó la conexión pero tardó más que el *timeout* configurado (`proxy_read_timeout`) en responder.
   - **`301 Moved Permanently` vs `302 Found`:** `301` declara una redirección permanente (los buscadores actualizan el enlace y los navegadores cachean el destino); `302` es una redirección temporal (útil en mantenimientos o flujos de login sin invalidar la URL original).

4. **¿Por qué en HTTPS hace falta SNI? ¿Qué transporte usa HTTP/3 y qué problema de HTTP/2 resuelve?**  
   - **SNI (*Server Name Indication*):** En HTTPS, el *handshake* TLS ocurre **antes** de que viaje la petición HTTP cifrada (incluida la cabecera `Host`). Sin SNI, el servidor no sabría qué certificado digital presentar al compartir una IP:puerto para varios dominios. Con SNI, el cliente envía el nombre de dominio en claro dentro del mensaje `ClientHello` de TLS.
   - **HTTP/3:** Utiliza **QUIC sobre UDP** (con TLS 1.3 integrado). Resuelve el **bloqueo de cabeza de línea (*Head-of-Line blocking*) a nivel de transporte TCP** presente en HTTP/2: en HTTP/2, aunque haya múltiples flujos multiplexados, todos comparten un único flujo TCP y la pérdida de un solo paquete detiene todos los flujos; en QUIC, cada flujo es independiente dentro de la conexión UDP, de modo que una pérdida solo afecta al flujo implicado.

5. **Tabla comparativa Apache frente a Nginx:**

| Criterio | Apache HTTP Server `2.4` | Nginx `1.26` |
| :--- | :--- | :--- |
| **Modelo de concurrencia** | Basado en MPM (*Multi-Processing Module*): `prefork` (procesos), `worker` (hilos) o `event` (hilos + gestión asíncrona de *keep-alive*, por defecto en Debian 13). | Arquitectura orientada a eventos asíncronos y no bloqueantes: un proceso `master` y pocos `worker` monohilo que atienden miles de conexiones simultáneas. |
| **`.htaccess`** | Sí lo soporta cuando `AllowOverride` no es `None`; permite delegar reglas por directorio a costa de rendimiento y descentralización. | No existe; toda la configuración está centralizada en `/etc/nginx/` y se compila en memoria al arrancar/recargar. |
| **Contenido dinámico** | Puede ejecutar PHP embebido (`mod_php`, fuerza `prefork`) o delegar mediante `proxy_fcgi` a PHP-FPM (compatible con `event`). | Siempre delega a procesos externos mediante `fastcgi_pass` (PHP-FPM), `uwsgi_pass` o `proxy_pass`. |
| **Uso típico** | *Hosting* compartido, aplicaciones heredadas que dependen de `.htaccess` y entornos con módulos dinámicos (`a2enmod`). | Servicio de estáticos de alta concurrencia, proxy inverso, terminación TLS y balanceo ligero delante de *backends*. |

---

## T2. Apache y Nginx: instalación, módulos, URLs y sitios virtuales (criterios b, c, d)

### Parte A — Instalación, endurecimiento inicial y validación

1. **Versiones, MPM activo, módulos de Nginx, estado de servicios y sockets:**
   - **Comando (en `servidor`):** `/usr/sbin/apache2 -v && /usr/sbin/apache2ctl -V`, `/usr/sbin/nginx -V`, `sudo systemctl status apache2 nginx`, `sudo ss -tlnp | grep -E ':(80|53)\b'`
   - **Salida observada:** Apache `2.4.71 (Debian)` con **MPM `event`**; Nginx `1.26.3` compilado con `--with-http_ssl_module`, `--with-http_v2_module`, `--with-http_v3_module`, `--with-http_stub_status_module` y `--with-http_realip_module`; servicios `active (running)` escuchando respectivamente en `192.168.10.20:80` y `192.168.10.21:80`.
   - **Interpretación:** Ambos servidores están instalados, habilitados al arranque y aislados por IP sin conflictos de puerto.

![Versiones, MPM y módulos de Apache y Nginx](screenshots/t2/t2_01_versiones_mpm_modulos.png)
![Estado systemd y sockets TCP en escucha](screenshots/t2/t2_02_status_ss.png)

2. **Ocultación de versión (`ServerTokens Prod`, `ServerSignature Off`, `server_tokens off`):**
   - **Comando (`cliente`):** `curl -s -I http://web-apache.asir.lan/` y `curl -s -I http://web-nginx.asir.lan/` (antes y después de editar [configs/apache2/security.conf](configs/apache2/security.conf) y [configs/nginx/nginx.conf](configs/nginx/nginx.conf)).
   - **Salida observada:** Antes se exponía `Server: Apache/2.4.71 (Debian)` (y pie `<address>...` en páginas 404) y `Server: nginx/1.26.3`; después solo devuelven `Server: Apache` y `Server: nginx`, desapareciendo la firma en errores 404.
   - **Interpretación:** Reducir la información de versión dificulta la enumeración automatizada de vulnerabilidades específicas (*fingerprinting*).

![Cabeceras Server antes de endurecer](screenshots/t2/t2_03_tokens_antes.png)
![Cabeceras Server tras endurecer](screenshots/t2/t2_04_tokens_despues.png)

3. **Detección de errores de sintaxis y diferencia entre `reload` y `restart`:**
   - **Comando (`servidor`):** Se inyecta una directiva inválida (`DirectivaInvalida on` en Apache y `directiva_invalida on;` en Nginx) y se valida con `sudo apache2ctl -t` y `sudo nginx -t`.
   - **Salida observada:** `AH00526: Syntax error ... Invalid command 'DirectivaInvalida'` y `[emerg] unknown directive "directiva_invalida" ... test failed`. Tras retirarlo, ambos devuelven `Syntax OK` / `test is successful`.
   - **Interpretación:** Validar antes de recargar evita caídas de servicio: `reload` envía una señal de recarga graciosa (`SIGHUP` / `graceful`) manteniendo conexiones activas y rechazando aplicar una configuración errónea, mientras que `restart` detiene el demonio por completo y, si hay error de sintaxis, deja el servicio caído.

![Validación de errores de sintaxis](screenshots/t2/t2_05_error_sintaxis.png)

### Parte B — Sitios virtuales y algoritmo de `location`

4. **Sitios virtuales en Apache (`web1.asir.lan`, `web2.asir.lan`, puerto `8080` interno):**
   - Configurados con `DocumentRoot` propio, logs independientes y `Options -Indexes`, más el sitio por puerto `192.168.10.20:8080` restringido con `Require ip 192.168.10.0/24` ([configs/apache2/030-panel8080.conf](configs/apache2/030-panel8080.conf)).
   - **Salida observada (`cliente`):** `web1` y `web2` responden con su contenido; `/sinindex/` devuelve `HTTP 403` (sin listado de directorio); `:8080` devuelve `200` desde `192.168.10.50` y `403` desde `--interface 10.99.0.50`.
   - **Interpretación:** El control `Options -Indexes` impide exponer listados de ficheros y el sitio de administración en `:8080` queda aislado a la LAN.

5. **`apache2ctl -S` y sitio neutro por defecto:**
   - **Salida observada:** Inicialmente `apache2ctl -S` mostraba `default server web1.asir.lan`, por lo que `curl http://192.168.10.20/` sin `Host` servía `web1.asir.lan`. Al crear [configs/apache2/000-neutro.conf](configs/apache2/000-neutro.conf) (`ServerName default.invalid`), cualquier petición sin nombre conocido recibe `<h1>Sitio neutro - Host no especificado</h1>`.
   - **Interpretación:** El orden alfabético de `sites-enabled` (`000-` primero) determina el vhost predeterminado por IP:puerto en Apache.

![apache2ctl -S antes del sitio neutro](screenshots/t2/t2_06_apache_vhosts_sin_neutro.png)
![Pruebas de vhosts y puerto 8080](screenshots/t2/t2_07_apache_vhosts_pruebas.png)
![Respuesta del sitio neutro](screenshots/t2/t2_08_apache_neutro.png)

6. **Nginx: `intranet.asir.lan` y `default_server` con `return 444`:**
   - **Comando:** `curl -v -H 'Host: x.asir.lan' http://192.168.10.21/`
   - **Salida observada:** `curl: (52) Empty reply from server` porque [configs/nginx/000-default-444](configs/nginx/000-default-444) cierra la conexión TCP inmediatamente sin enviar respuesta HTTP.
   - **Interpretación:** El código interno `444` de Nginx ahorra ancho de banda y evita revelar información ante escaneos directos por IP o cabeceras `Host` desconocidas.

7. **Ejercicio de selección de `location` en Nginx:**
   Bloques configurados:
   - `A`: `location /` (prefijo normal)
   - `B`: `location /docs/` (prefijo normal)
   - `C`: `location ^~ /static/` (prefijo que detiene regex)
   - `D`: `location ~* \.(png|css)$` (regex insensible a mayúsculas)
   - `E`: `location ~ ^/docs/.*\.pdf$` (regex sensible a mayúsculas)
   - `F`: `location = /docs/` (coincidencia exacta)

   | Petición | Predicción previa | Resultado real | Motivo según el algoritmo de Nginx |
   | :--- | :---: | :---: | :--- |
   | `/` | `A` | `A` | Prefijo más largo `/` (sin regex coincidente). |
   | `/docs/` | `F` | `F` | Coincidencia exacta `= /docs/` (gana inmediatamente en el paso 1). |
   | `/docs/guia.html` | `B` | `B` | Prefijo más largo `/docs/` sin `^~`; ninguna regex coincide, se usa `B`. |
   | `/docs/guia.pdf` | `E` | `E` | Prefijo `/docs/` (sin `^~`), luego gana la regex `E` (`\.pdf$`). |
   | `/docs/logo.PNG` | `D` | `D` | La regex `D` usa `~*` (insensible a mayúsculas) y coincide con `.PNG`. |
   | `/static/logo.png` | `C` | `C` | El prefijo más largo `/static/` tiene `^~`, por lo que detiene la evaluación de regex (`D`). |
   | `/img/logo.png` | `D` | `D` | Prefijo más largo `/` (normal), se evalúan regex y coincide `D`. |

   **Conclusión:** Las 7 predicciones coincidieron al 100 % con la ejecución real.

![Nginx default_server 444 y ejercicio de location](screenshots/t2/t2_09_nginx_444_y_location.png)

### Parte C — Módulos, mapeo de URLs y cabeceras de seguridad

8. **Gestión de módulos en Apache (`apache2ctl -M`):**
   - **Comando:** `sudo a2enmod rewrite headers userdir status && sudo a2dismod autoindex && sudo systemctl reload apache2`
   - **Salida observada:** Antes estaban cargados `autoindex_module` y `status_module`; después quedan activos `headers_module`, `rewrite_module`, `status_module` y `userdir_module`, eliminándose `autoindex`.
   - **Interpretación:** Se habilitan solo los módulos necesarios y se elimina `autoindex` para impedir listados accidentales de directorios.

![Módulos Apache antes](screenshots/t2/t2_10_modulos_antes.png)
![Módulos Apache después](screenshots/t2/t2_11_modulos_despues.png)

9. **Mapeo de URLs, redirecciones y `last` frente a `break` en Nginx:**
   - `/docs/` → `/srv/documentacion/`: `Alias /docs /srv/documentacion` en Apache y `location /docs/ { alias /srv/documentacion/; }` en Nginx (`HTTP 200`, `Content-Length: 47` para `manual.txt`).
   - `/viejo` → `/nuevo`: `Redirect permanent` en Apache y `location = /viejo { return 301 ...; }` en Nginx (`HTTP 301 Moved Permanently`).
   - `/articulo/42` → `/articulo.php?id=42`: reescritura interna con `RewriteRule ^/?articulo/([0-9]+)$ /articulo.php?id=$1 [L]` y `rewrite ^/articulo/([0-9]+)$ /articulo.php?id=$1 last;`. El cliente obtiene `HTTP 200` manteniendo `REQUEST_URI=/articulo/42` e `id=42` sin redirección visible.
   - **Diferencia entre `last` y `break` en Nginx:** En `/prueba-last/42` con `rewrite ^/prueba-last/(.*)$ /destino/$1 last;`, Nginx reinicia la búsqueda de `location` con la nueva URI `/destino/42` y entra en `location /destino/`, devolviendo `200`. En `/prueba-break/42` con `rewrite ^/prueba-break/(.*)$ /destino/$1 break;`, Nginx **no** busca un nuevo `location` y sigue procesando en el `location` actual contra disco, devolviendo `404` porque `/var/www/intranet/destino/42` no existe.

![Mapeos de URLs en Apache y Nginx](screenshots/t2/t2_12_mapeos_urls.png)
![Comparativa last/break y cabeceras en Nginx](screenshots/t2/t2_13_last_break_headers.png)

10. **Cabeceras de seguridad y herencia de `add_header` en Nginx:**
    - Añadidas `X-Content-Type-Options: nosniff` y `X-Frame-Options: SAMEORIGIN` con `Header always set` en Apache y `add_header ... always` en Nginx.
    - **¿Qué pasa en Nginx si añades otro `add_header` dentro de un `location`?** Como se observa en `/sub-header/` (`t2_13_last_break_headers.png`), definir `add_header X-Local-Only "1";` dentro de un `location` **anula todas las directivas `add_header` heredadas** del bloque `server` o `http` padre (desaparecen `X-Content-Type-Options` y `X-Frame-Options`), por lo que es obligatorio repetir todas las cabeceras de seguridad en ese `location` o incluirlas desde un *snippet*.

---

## T3. Autenticación y control de acceso (criterio e)

### 3.1 Apache en `web1.asir.lan`

1. **`/privado` (Basic + bcrypt):** Fichero `/etc/apache2/.htpasswd` creado con `htpasswd -c -B` para `ana` y `luis`. Sin credenciales devuelve `HTTP 401` con `WWW-Authenticate: Basic realm="Zona privada"`; con `ana` válido `200`, con contraseña errónea `401`.
2. **`/digest` (Digest + fallo de *realm*):** Creado con `htdigest -c /etc/apache2/.htdigest "Zona privada" ana`. Al configurar inicialmente un `AuthName` distinto al *realm* almacenado en `.htdigest`, incluso la contraseña correcta falla con `401` porque el hash MD5 de Digest incluye el *realm* (`MD5(user:realm:password)`); al igualar `AuthName "Zona privada"`, responde `200`.
3. **`/lan` (control por IP):** `Require ip 192.168.10.0/24`. Desde `192.168.10.50` devuelve `200`; desde `10.99.0.50` devuelve `403 Forbidden`.
4. **`/mixto` (`<RequireAll>` vs `<RequireAny>`):**
   - Con `<RequireAll>` (IP **y** usuario): desde la LAN sin auth pide credenciales (`401`); con auth devuelve `200`; desde fuera (`10.99.0.50`) devuelve `403` incluso con credenciales válidas al fallar la condición de IP.
   - Con `<RequireAny>` (IP **o** usuario): desde la LAN entra directo (`200`); desde fuera sin auth devuelve `401`, y con credenciales válidas devuelve `200`.
5. **`/grupo` (`AuthGroupFile`):** Con `profes: ana`, `ana` obtiene `200` y `luis` (aunque autenticado en `.htpasswd`) recibe `401`.
6. **`.htaccess` en `/proyectos/`:** Con `AllowOverride None`, `/proyectos/` ignora el `.htaccess` y devuelve `200` sin pedir clave; al activar `AllowOverride AuthConfig`, exige autenticación (`401` sin usuario, `200` con `ana`).
   - **Coste de rendimiento:** Con `AllowOverride` distinto de `None`, Apache debe buscar y parsear ficheros `.htaccess` en **cada directorio del árbol de la ruta en cada petición HTTP**, multiplicando llamadas `stat()`/`open()` y descentralizando la política de seguridad.

![T3 Apache Basic y fallo de Digest](screenshots/t3/t3_01_apache_basic_digest_fallo.png)
![T3 Apache Digest correcto, LAN, Grupo y AllowOverride None](screenshots/t3/t3_02_apache_digest_lan_grupo_htaccess_off.png)
![T3 Apache RequireAll](screenshots/t3/t3_03_apache_requireall.png)
![T3 Apache RequireAny y .htaccess activo](screenshots/t3/t3_04_apache_requireany_htaccess_on.png)

### 3.2 Nginx en `intranet.asir.lan/admin/`: `satisfy any` vs `satisfy all`

| Origen | Credenciales | `satisfy any` | `satisfy all` |
| :--- | :--- | :---: | :---: |
| LAN (`192.168.10.50`) | Sin credenciales | `200` | `401` |
| LAN (`192.168.10.50`) | Erróneas (`ana:mal`) | `200` | `401` |
| LAN (`192.168.10.50`) | Válidas (`ana`) | `200` | `200` |
| Externa (`10.99.0.50`) | Sin credenciales | `401` | `403` |
| Externa (`10.99.0.50`) | Erróneas (`ana:mal`) | `401` | `403` |
| Externa (`10.99.0.50`) | Válidas (`ana`) | `200` | `403` |

![T3 Nginx satisfy any](screenshots/t3/t3_05_nginx_satisfy_any.png)
![T3 Nginx satisfy all](screenshots/t3/t3_06_nginx_satisfy_all.png)

### 3.3 Captura de autenticación Basic sobre HTTP y conclusión de seguridad

- **Captura:** [pcaps/t3-basic-http.pcap](pcaps/t3-basic-http.pcap)
- **Comando:** `tshark -r /tmp/t3-basic-http.pcap -Y 'http.authorization' -T fields -e http.request.method -e http.request.uri -e http.authorization` y `echo 'YW5hOkFzaXIyMDI2IQ==' | base64 -d`
- **Salida observada:** `GET /privado/ Basic YW5hOkFzaXIyMDI2IQ==` que al decodificar en Base64 revela directamente `usuario:contraseña` en texto plano.
- **Conclusión de seguridad:** Base64 es una codificación reversible, **no** un cifrado. Usar autenticación Basic sobre HTTP plano equivale a enviar las credenciales en claro por la red, por lo que **es obligatorio encapsularla siempre sobre HTTPS (TLS)** como se implementa en T4.

![Captura Wireshark/tshark de Basic Auth sobre HTTP](screenshots/t3/t3_07_captura_basic_base64.png)

---

## T4. CA propia y HTTPS endurecido (criterios f, g)

### Parte A — Certificados digitales y PKI interna

1. **CA raíz (`ASIR Root CA`):** Creada en `ca` (`192.168.10.30`, almacenada en `/etc/ssl/asir-ca/`) con clave RSA de 4096 bits protegida con `chmod 600 asir-ca.key` y validez de 10 años (`3650` días).
2. **Claves y CSR en cada servidor:** Generadas claves RSA de 2048 bits (`chmod 600`) y CSR individuales para `web1`, `web2`, `intranet` y `www`. **Solo el `.csr` viaja a la CA**; las claves privadas permanecen en `/etc/ssl/private/` de cada servidor y nunca salen de él. Los certificados se firman con `basicConstraints = CA:FALSE`, `extendedKeyUsage = serverAuth`, **SAN (`subjectAltName`)** y validez de `397` días (máximo estándar de los navegadores). Para HAProxy se empaqueta certificado + clave en `/etc/haproxy/certs/www.pem` (`chmod 600`).
3. **Verificación X.509:** `openssl x509 -noout -subject -issuer -dates -ext subjectAltName` confirma sujeto, emisor (`CN=ASIR Root CA`), fechas (`Dec 14 2026` – `Jan 15 2028`) y SAN; `openssl verify -CAfile asir-ca.crt` devuelve `OK` para los 4 certificados.

![CA raíz y ficheros de firma](screenshots/t4/t4_01_ca_y_firmas.png)
![Verificación openssl x509 y verify](screenshots/t4/t4_02_verificacion_cert.png)

4. **Confianza en `cliente` (sistema y Firefox):**
   - Sistema Debian: copiado `asir-ca.crt` a `/usr/local/share/ca-certificates/` y ejecutado `update-ca-certificates`, creando el enlace `/etc/ssl/certs/asir-ca.pem`.
   - Firefox ESR: importado en el almacén NSS del perfil (`/home/alvaro/.config/mozilla/firefox/...`) verificando con `certutil -L` los atributos de confianza `CT,C,C`.

![Confianza de la CA en sistema y Firefox](screenshots/t4/t4_03_ca_en_cliente.png)

5. **Opcional (+1 en f): `step-ca` con aprovisionador ACME y `certbot`:**
   - Instalado `step-ca 0.30.2` escuchando en `https://ca.asir.lan:443/acme/acme/directory` y emitido certificado automatizado para `intranet.asir.lan` mediante `certbot certonly --webroot -w /var/www/intranet -d intranet.asir.lan --server https://ca.asir.lan/acme/acme/directory`.
   - **¿Por qué Let's Encrypt real no sirve en el aula?** Porque Let's Encrypt exige validar la propiedad del dominio mediante retos públicos (`HTTP-01` alcanzando el puerto 80 desde Internet, `DNS-01` consultando registros TXT en DNS público o `TLS-ALPN-01`), algo imposible con un dominio privado `.lan` en una red aislada sin resolución ni enrutamiento público.

![Opcional step-ca ACME y certbot](screenshots/t4/t4_opcional_stepca_certbot.png)

### Parte B — Comunicaciones seguras (TLS endurecido)

6. **SNI en Apache (`web1` y `web2` en `192.168.10.20:443`) y Nginx (`intranet`):**
   - `openssl s_client -connect 192.168.10.20:443 -servername web1.asir.lan` entrega `CN=web1.asir.lan` (`DNS:web1.asir.lan, DNS:www.web1.asir.lan`).
   - `openssl s_client -connect 192.168.10.20:443 -servername web2.asir.lan` entrega `CN=web2.asir.lan` (`DNS:web2.asir.lan`).
   - **Interpretación:** Ambos sitios comparten IP y puerto 443 gracias a que SNI indica en el `ClientHello` qué certificado debe presentar Apache.

7. **Política TLS aplicada y justificación (CCN-CERT BP/07 y Mozilla *Intermediate*):**
   - **Solo TLS 1.2 y TLS 1.3** (`SSLProtocol -all +TLSv1.2 +TLSv1.3` / `ssl_protocols TLSv1.2 TLSv1.3`): elimina SSLv3 (POODLE), TLS 1.0 y TLS 1.1, obsoletos por debilidades criptográficas según CCN-CERT BP/07 y RFC 8996.
   - **Suites ECDHE + AEAD y preferencia al cliente** (`SSLHonorCipherOrder off` / `ssl_prefer_server_ciphers off`): perfil *Intermediate* de Mozilla para TLS 1.2/1.3, garantizando *Forward Secrecy* (ECDHE) y cifrado autenticado (AES-GCM, ChaCha20-Poly1305).
   - **Tickets de sesión desactivados** (`SSLSessionTickets off` / `ssl_session_tickets off`): evita comprometer el secreto perfecto hacia delante si no se rotan periódicamente las claves de tickets en memoria.
   - **Redirección `301` HTTP → HTTPS + HSTS (`max-age=63072000`, 2 años):** obliga a todos los clientes a usar HTTPS y previene ataques de degradación (*SSL stripping*) durante el periodo `max-age`.
   - **Cabeceras de seguridad:** `X-Content-Type-Options: nosniff` (evita *MIME sniffing*), `X-Frame-Options: SAMEORIGIN` (anti-*clickjacking*) y `Referrer-Policy: strict-origin-when-cross-origin`.

8. **Pruebas de verificación (`openssl s_client`, `curl -I` y comparativa `testssl.sh`):**
   - `openssl s_client ... -tls1_1`: falla en el cliente (`no protocols available`) al no negociarse TLS 1.1.
   - `openssl s_client ... -tls1_3`: conecta con `Protocol: TLSv1.3`, `Cipher: TLS_AES_256_GCM_SHA384` y `Verify return code: 0 (ok)`.
   - `curl -sI http://web1.asir.lan/` y `http://intranet.asir.lan/`: `HTTP/1.1 301 Moved Permanently` hacia `https://...`.
   - `curl -sI https://...`: presencia confirmada de `Strict-Transport-Security: max-age=63072000`, `X-Content-Type-Options`, `X-Frame-Options` y `Referrer-Policy`.
   - **Comparativa `testssl.sh` (antes vs después):** Antes `testssl.sh` reportaba `Strict Transport Security: not offered` y `Security headers: --`; tras el endurecimiento muestra `Strict Transport Security: 730 days=63072000 s` y las tres cabeceras de seguridad activas, manteniendo SSLv2/SSLv3/TLS1.0/TLS1.1 deshabilitados (`not offered`).

![SNI y testssl.sh antes del endurecimiento](screenshots/t4/t4_04_sni_y_testssl_antes.png)
![Pruebas TLS 1.1, TLS 1.3, 301 y cabeceras HSTS](screenshots/t4/t4_05_https_endurecido_pruebas.png)
![testssl.sh después del endurecimiento y diff](screenshots/t4/t4_06_testssl_despues.png)

9. **Captura de autenticación Basic sobre HTTPS (`t4-https.pcap`):**
   - **Captura:** [pcaps/t4-https.pcap](pcaps/t4-https.pcap)
   - **Salida observada:** `tshark -r /tmp/t4-https.pcap -Y 'http'` no encuentra **ningún** paquete HTTP en claro; todo el tráfico de aplicación aparece cifrado como `TLSv1.3 Application Data`. Sin embargo, inspeccionando el `ClientHello` (`tls.handshake.type == 1`), **sigue viéndose en claro la extensión SNI (`Server Name: web1.asir.lan`)** y las versiones soportadas.
   - **Interpretación:** TLS protege completamente la cabecera `Authorization` y los datos de aplicación, mientras que el nombre del servidor consultado permanece visible en el *handshake* salvo que se utilice ECH (*Encrypted Client Hello*).

![Captura HTTPS y visibilidad de SNI](screenshots/t4/t4_07_captura_https_sni.png)

---

## T5. Proxy inverso, balanceo y pruebas de rendimiento (criterios g, h)

### Parte A — Proxy inverso y balanceo de carga con HAProxy

1. **Proxy inverso `/legado/` en Nginx (`192.168.10.21`) hacia Apache (`192.168.10.20`) + `mod_remoteip`:**
   - En [configs/nginx/intranet](configs/nginx/intranet) se publica `location ^~ /legado/` (el modificador `^~` evita que `location ~ \.php$` intercepte `/legado/lento.php`) con `proxy_pass http://192.168.10.20/;`, `proxy_bind 192.168.10.21;` y las cabeceras `Host`, `X-Real-IP`, `X-Forwarded-For` y `X-Forwarded-Proto`.
   - En Apache se habilita `mod_remoteip` ([configs/apache2/remoteip.conf](configs/apache2/remoteip.conf)) con `RemoteIPHeader X-Forwarded-For` y **`RemoteIPInternalProxy 192.168.10.21 192.168.10.25`** (necesario porque `RemoteIPTrustedProxy` descarta IPs privadas RFC 1918 cuando el cliente también tiene IP privada), y se sustituye `%h` por `%a` en `LogFormat` ([configs/apache2/log-tiempos.conf](configs/apache2/log-tiempos.conf)).
   - **Salida observada:** `curl -sI https://intranet.asir.lan/legado/` devuelve `HTTP/2 200` y `/var/log/apache2/web_apache_access.log` pasa de registrar `192.168.10.21` a registrar la IP real del cliente `192.168.10.50`.

![Proxy inverso /legado/ y IP real en log de Apache](screenshots/t5/t5_01_proxy_remoteip.png)

2. **HAProxy en `lb` (`192.168.10.25`) para `www.asir.lan`:**
   - Configurado en [configs/haproxy/haproxy.cfg](configs/haproxy/haproxy.cfg): terminación TLS con `/etc/haproxy/certs/www.pem` (`alpn h2,http/1.1`, TLS 1.2/1.3, `no-tls-tickets`), redirección `301` de `:80` a `:443`, *round-robin* entre `apache` (`192.168.10.20:80`) y `nginx` (`192.168.10.21:80`), *health check* HTTP `GET /salud` (`inter 1s fall 2 rise 2`) y panel de estadísticas protegido en `192.168.10.25:8404/stats` (`401` sin credenciales, `200` autenticado).

3. **Reparto *round-robin* y *failover* automático:**
   - **Comando (`cliente`):** 6 peticiones consecutivas `curl -s https://www.asir.lan/` sin enviar cookies.
   - **Salida observada:** Alternancia exacta `Apache` → `Nginx` → `Apache` → `Nginx` → `Apache` → `Nginx`. Al ejecutar `sudo systemctl stop nginx` en `servidor`, HAProxy detecta el fallo en `/salud` y las 4 peticiones siguientes responden sin errores desde `Backend: Apache (192.168.10.20)`.

![Balanceo round-robin, failover y estadísticas HAProxy](screenshots/t5/t5_02_haproxy_balanceo_failover.png)

4. **Persistencia con `cookie SRV insert indirect nocache`:**
   - **Comando (`cliente`):** `curl -s -i -c /tmp/srv_cookies.txt https://www.asir.lan/` seguido de 6 peticiones con `-b /tmp/srv_cookies.txt`.
   - **Salida observada:** HAProxy inserta `set-cookie: SRV=a; path=/` y las 6 peticiones posteriores quedan fijadas en `Backend: Apache (192.168.10.20)`.
   - **Relación con el problema del carrito del RA2:** Cuando el balanceo (por DNS en RA2 o por *round-robin* en RA3) reparte peticiones entre nodos que guardan la sesión HTTP en memoria local, un salto de *backend* pierde el carrito de compra. La cookie `SRV` mantiene al usuario en el mismo *backend* (*sticky session*), aunque en producción la solución ideal sin punto único de afinidad es externalizar las sesiones en Redis o base de datos compartida.

![Persistencia por cookie SRV en HAProxy](screenshots/t5/t5_03_haproxy_persistencia_cookie.png)

### Parte B — Monitorización y pruebas de rendimiento

5. **`server-status` (Apache) y `stub_status` (Nginx) restringidos y capturados bajo carga:**
   - Ambos endpoints ([configs/apache2/status.conf](configs/apache2/status.conf) y [configs/nginx/www-backend](configs/nginx/www-backend)) solo permiten `127.0.0.1` y `192.168.10.0/24` (`200` desde `192.168.10.50`, `403` desde `10.99.0.50`).
   - **Interpretación de campos durante carga (`ab -n 4000 -c 50`):**
     - **Apache `/server-status?auto`:** `Total Accesses: 1537` (peticiones servidas desde el arranque), `ReqPerSec: .694532` (media acumulada desde `Uptime`), `BusyWorkers: 1` / `IdleWorkers: 49` (hilos atendiendo peticiones en ese instante frente a disponibles) y `Scoreboard` (`_` esperando, `W` enviando respuesta, `.` hueco libre).
     - **Nginx `/nginx_status`:** `Active connections: 3` (conexiones abiertas totales), `accepts handled requests: 1537 1537 1536` (al coincidir `accepts == handled` no hay conexiones descartadas por límite de `worker_connections`), `Reading: 0 Writing: 2 Waiting: 1` (0 leyendo cabeceras, 2 escribiendo respuesta al cliente y 1 en *keep-alive* inactivo).

![Restricción y captura de monitores bajo carga](screenshots/t5/t5_04_monitores_bajo_carga.png)

6. **Script `check_web.sh` y temporizador `systemd` cada 5 minutos:**
   - Implementado en [scripts/check_web.sh](scripts/check_web.sh) junto a [scripts/check-web.service](scripts/check-web.service) y [scripts/check-web.timer](scripts/check-web.timer) (`OnUnitActiveSec=5min`, salida en `/var/log/check_web.log`).
   - **Salida observada:** Con las 6 URLs activas devuelve código de salida `0`; al incluir `https://web1.asir.lan/noexiste_404` registra `FAIL ... HTTP 404` y retorna código `1`. `systemctl list-timers check-web.timer` confirma la ejecución periódica activa.

![Ejecución de check_web.sh y temporizador systemd](screenshots/t5/t5_05_check_web_systemd.png)

7. **Pruebas de carga con `ab` (3 repeticiones cada una, `-n 2000 -c 50` sobre `bench.html` idéntico de ~4 KB):**

| Prueba | Destino | RPS (R1 / R2 / R3) | Media RPS | Latencia media (ms) | p95 media (ms) |
| :--- | :--- | :---: | :---: | :---: | :---: |
| **P1** | Apache HTTP (`http://web-apache.asir.lan/bench.html`) | 5128,90 / 5190,41 / 5311,08 | **5210,13** | **9,60 ms** | **18,3 ms** |
| **P2** | Nginx HTTP (`http://web-nginx.asir.lan/bench.html`) | 6115,18 / 5847,12 / 5739,14 | **5900,48** | **8,48 ms** | **9,7 ms** |
| **P3** | Apache HTTP con `-k` (*keep-alive*) | 8413,05 / 8349,16 / 7814,27 | **8192,16** | **6,11 ms** | **21,0 ms** |
| **P4** | Apache HTTPS (`https://web1.asir.lan/bench.html`) | 560,08 / 541,91 / 469,94 | **523,98** | **95,98 ms** | **157,7 ms** |
| **P5** | `www.asir.lan` vía HAProxy HTTPS (`https://www.asir.lan/bench.html`) | 560,30 / 567,19 / 564,12 | **563,87** | **88,68 ms** | **114,7 ms** |
| **P6 (opc.)** | Apache + Varnish HTTP (`http://web-apache.asir.lan:6081/bench.html`) | 4732,10 / 4885,83 / 4907,73 | **4841,89** | **10,33 ms** | **12,0 ms** |

![Varnish headers y resumen de benchmarks ab](screenshots/t5/t5_06_ab_benchmarks_varnish.png)

8. **Conclusiones de rendimiento:**
   - **¿Qué servidor rinde más con estáticos y por qué?** Nginx (`5900` RPS y `p95 = 9,7 ms`) supera a Apache (`5210` RPS y `p95 = 18,3 ms`) porque su bucle de eventos asíncrono y `sendfile` reducen cambios de contexto y ofrecen una cola de latencia más estable bajo 50 conexiones simultáneas.
   - **¿Cuánto cuesta TLS?** Pasar de P1 HTTP (`5210` RPS / `9,60 ms`) a P4 HTTPS sin *keep-alive* (`524` RPS / `95,98 ms`) reduce el rendimiento casi **10 veces** (~90 % menos RPS), porque cada una de las 2.000 peticiones realiza un *handshake* TLS 1.3 completo con firma asimétrica RSA-2048.
   - **¿Qué aporta *keep-alive* (`-k`)?** P3 salta de `5210` a **`8192` RPS** (+57 %) y baja la latencia media a `6,11 ms` al reutilizar conexiones TCP abiertas (nota: en P3, `ab` contabilizó 4–55 cierres por `MaxKeepAliveRequests 100` como variaciones de longitud/cierre esperado en *keep-alive*).
   - **¿Qué aporta Varnish (P6 opcional)?** Verificado `X-Varnish` y `Age: 0 -> 2` (`MISS -> HIT`). En un estático de 4 KB ya cacheado en RAM del kernel por Apache, Varnish reduce el `p95` (`12,0 ms` frente a `18,3 ms`), pero no supera en RPS puros a Apache directo (`4842` vs `5210`) al añadir un salto TCP intermedio; su ganancia real aparece frente a *backends* dinámicos lentos (PHP/BD).
   - **Limitaciones de `ab`:** Solo envía HTTP/1.0 (sin *keep-alive* salvo `-k`), es **monohilo** (el propio generador puede saturar un núcleo en HTTPS), no soporta **HTTP/2** ni multiplexación y reporta falsos `Failed requests` si varía el tamaño o se cierra una conexión tras `MaxKeepAliveRequests`. En producción conviene usar `wrk`, `hey` u `oha`.

---

## T6. Logs: estadísticas e incidencias (criterio i)

### 6.1 Formatos `tiempos` en Apache y Nginx

- **Apache ([configs/apache2/log-tiempos.conf](configs/apache2/log-tiempos.conf)):** `LogFormat "%a %l %u %t \"%r\" %>s %O %D \"%{Referer}i\" \"%{User-Agent}i\"" tiempos` (`%a` registra la IP real tras `mod_remoteip` y `%D` el tiempo de servicio en microsegundos).
- **Nginx ([configs/nginx/log_tiempos.conf](configs/nginx/log_tiempos.conf)):** Incluye `rt=$request_time urt=$upstream_response_time` al final de cada línea.
- **Tráfico generado:** Peticiones normales, 404, escaneos y peticiones lentas a `/lento.php` (`usleep(650000)`, ~0,65 s) tanto directo como vía proxy `/legado/lento.php` (`650785 µs` en Apache; `rt=0.651 urt=0.651` en Nginx).

![Logs con formato tiempos en Apache y Nginx](screenshots/t6/t6_01_logs_tiempos.png)

### 6.2 Estadísticas con `awk` / `sort` / `uniq`

- **Top IPs (`intranet_access.log`):** `133` de `192.168.10.50` y `15` de `10.99.0.50` (en `web_apache_access.log`, `15968` de `192.168.10.50` tras las cargas de `ab`).
- **Distribución de códigos (`intranet_access.log`):** `105` `200`, `21` `404`, `12` `403`, `7` `401`, `2` `429`, `1` `301`.
- **Top URLs (`intranet_access.log`):** `/admin/` (30), `/` (24), `/docs/manual.txt` (16), `/articulo/42` (16), `/legado/bench.html` (15), `/limitado` (10), `/wp-login.php` (4), `/legado/lento.php` (4), `/.env` (4), `/lento.php` (3).
- **Top 404:** `/wp-login.php` (4), `/.env` (4), `/legado/lento.php` (3, previas a añadir `^~`), `/xmlrpc.php` (2), `/phpmyadmin` (2), `/noexiste` (2).
- **Peticiones `> 0,5 s`:** En Nginx `4` registros con `rt=0.651..0.652 urt=0.650..0.651`; en Apache `4` registros en `650550..650762 us` (`0.651s`).

![Estadísticas awk/sort/uniq](screenshots/t6/t6_02_awk_estadisticas.png)

### 6.3 Informe GoAccess protegido en `https://intranet.asir.lan/stats/`

- **Generación:** `sudo goaccess /var/log/nginx/intranet_access.log --log-format='%h %^[%d:%t %^] "%r" %s %b "%R" "%u" %^' --date-format=%d/%b/%Y --time-format=%H:%M:%S -o /var/www/intranet/stats/index.html` (genera `700K` HTML).
- **Protección:** Bloque `location /stats/` en [configs/nginx/intranet](configs/nginx/intranet) reutilizando `/etc/nginx/.htpasswd` de T3. Sin credenciales devuelve `HTTP/2 401` (`Basic realm="Estadisticas GoAccess"`); con `ana` devuelve `HTTP 200` (`<title>Server&nbsp;Statistics</title>`).

![GoAccess generado y protegido con Basic](screenshots/t6/t6_03_goaccess_protegido.png)

### 6.4 Diagnóstico y resolución de incidencias

> **Nota sobre `incidencias.tar.gz`:** El archivo `incidencias.tar.gz` del enunciado no fue proporcionado en el entorno de trabajo, por lo que **no se ha omitido el apartado**: se han reproducido, capturado en logs reales, diagnosticado, corregido y verificado en el propio laboratorio los **6 casos exigidos**.

| Caso | Síntoma | Línea de log / evidencia observada | Causa raíz | Corrección y verificación |
| :--- | :--- | :--- | :--- | :--- |
| **1. `403` por permisos** | `GET /inc403/` devuelve `HTTP 403` | `[core:error] (13)Permission denied: AH00132: file permissions deny server access: /var/www/html/inc403/index.html` | Permisos `000` impiden lectura al usuario `www-data` | `chmod 644` (y `755` en directorios) → `HTTP 200` |
| **2. `alias` mal formado** | `GET /malalias/manual.txt` devuelve `HTTP 404` | `open() "/srv/documentacionmanual.txt" failed (2: No such file or directory)` | `location /malalias/` tenía `/` final pero `alias /srv/documentacion` no | Añadir `/` final (`alias /srv/documentacion/;`) → `HTTP 200` |
| **3. `502` backend caído** | `GET /badgw/` devuelve `HTTP 502` | `connect() failed (111: Connection refused) while connecting to upstream, upstream: "http://127.0.0.1:19999/"` | Puerto/servicio *upstream* inaccesible o detenido | Levantar servicio / corregir `proxy_pass` a `192.168.10.20` → `HTTP 200` |
| **4. `504` backend lento** | `GET /slowgw` devuelve `HTTP 504` | `upstream timed out (110: Connection timed out) while reading response header from upstream` | `proxy_read_timeout 100ms` inferior a `lento.php` (`650 ms`) | Ajustar `proxy_read_timeout 5s` (y optimizar backend) → `HTTP 200` |
| **5. Escaneo de rutas** | Ráfaga de `404` a `/.env`, `/wp-login.php`, `/phpmyadmin` | Entradas repetidas `"GET /.env HTTP/2.0" 404` desde `192.168.10.50` en `intranet_access.log` | Sondeo automatizado de rutas vulnerables | Regla `fail2ban` + `nftables` + `limit_req` → bloqueo automático |
| **6. Certificado sin intermedia** | Cliente no valida el certificado emitido por CA intermedia | `openssl verify -CAfile root_ca.crt cert.pem` → `error 20 at 0 depth lookup: unable to get local issuer certificate` | El servidor solo envía el certificado hoja sin la CA intermedia | Servir `fullchain.pem` (`-untrusted chain.pem` en `openssl verify`) → `OK` |

![Evidencias reales de log de las incidencias T6](screenshots/t6/t6_04_incidencias_logs.png)

### 6.5 Medidas automatizadas contra escaneo (`limit_req` y `fail2ban` + `nftables`)

1. **`limit_req` en Nginx ([configs/nginx/log_tiempos.conf](configs/nginx/log_tiempos.conf) y `/limitado` en `intranet`):**
   - Zona `scanlimit` (`rate=5r/m`) con `burst=2 nodelay` y `limit_req_status 429` usando `try_files` (no `return`, ya que `return` se evalúa antes de la fase `preaccess` de `limit_req`).
   - **Salida observada:** Los 3 primeros intentos devuelven `200`, los intentos 4 y 5 son rechazados inmediatamente con **`HTTP 429`**.
2. **`fail2ban` con filtro propio `nginx-scan` y acción `nftables`:**
   - Filtro [configs/fail2ban/nginx-scan.conf](configs/fail2ban/nginx-scan.conf) y *jail* [configs/fail2ban/nginx-scan.local](configs/fail2ban/nginx-scan.local) (`maxretry = 5`, `findtime = 60`, `bantime = 120`).
   - **Salida observada:** Tras 6 peticiones a `/.env`, `/wp-login.php`, `/phpmyadmin` y `/xmlrpc.php`, `fail2ban-client status nginx-scan` muestra `Banned IP list: 192.168.10.50`, `nft list table inet f2b-table` añade `192.168.10.50` al conjunto bloqueado en puertos `80, 443` y el siguiente `curl` desde `cliente` falla con `Connection refused` (posteriormente desbaneado con `fail2ban-client set nginx-scan unbanip 192.168.10.50` para continuar las pruebas).

![Demostración de limit_req 429 y bloqueo Fail2ban con nftables](screenshots/t6/t6_05_fail2ban_limit_req.png)

---

## T7. Documento de servicio de `asir.lan` (criterio j)

### 7.1 Objetivo y alcance
- **Objetivo:** Operar la plataforma web corporativa de `asir.lan` proporcionando sitios estáticos/dinámicos (Apache y Nginx+PHP-FPM), acceso HTTPS endosado por PKI interna, proxy inverso, balanceo con alta disponibilidad y monitorización activa.
- **Alcance:** Cubre la red interna `192.168.10.0/24` y los servicios `web-apache`, `web1`, `web2`, `intranet`, `www` (vía HAProxy), `ca` y `cliente`. Quedan fuera del alcance la publicación en Internet con IP pública, bases de datos transaccionales externas y almacenamiento compartido de sesiones en Redis.

### 7.2 Arquitectura
- **Flujo público principal (`www.asir.lan`):** `cliente (192.168.10.50)` → `HAProxy lb (192.168.10.25:443 TLS)` → *round-robin* con afinidad `SRV` → `Apache (192.168.10.20:80)` o `Nginx (192.168.10.21:80)`.
- **Flujo legado/intranet:** `cliente` → `Nginx intranet (192.168.10.21:443 TLS)` → PHP-FPM (`unix:/run/php/php8.4-fpm.sock`) o `proxy_pass` (`/legado/` → `Apache 192.168.10.20:80` con `mod_remoteip`).
- **Diagrama:** Véase el diagrama Mermaid de la sección [Escenario de laboratorio y topología](#escenario-de-laboratorio-y-topología).

### 7.3 Requisitos y versiones exactas
- **Sistema operativo:** `Debian GNU/Linux 13 (trixie)` (`servidor` y `cliente`).
- **Paquetes en `servidor`:**
  - `apache2` (`Apache/2.4.71 (Debian)`, MPM `event`) + `apache2-utils`
  - `nginx` (`nginx/1.26.3`)
  - `php8.4-fpm` (`PHP 8.4.28`)
  - `haproxy` (`HAProxy 3.0.11-1+deb13u5`)
  - `varnish` (`varnish-7.7.0`, opcional en `:6081`)
  - `bind9` (`BIND 9.20.30-1~deb13u1-Debian`)
  - `openssl` (`OpenSSL 3.5.10`), `step-ca` (`0.30.2`), `step-cli` (`0.31.0`), `certbot`
  - `goaccess` (`1.9.3`), `fail2ban` (`1.1.0`), `nftables` (`1.1.3`)
- **Paquetes en `cliente`:** `curl 8.14.1`, `apache2-utils` (`ab 2.3`), `tshark 4.4.19`, `tcpdump`, `testssl.sh`, `libnss3-tools` (`certutil`), `firefox-esr`.

### 7.4 Instalación reproducible
1. **Despliegue de red y DNS (si se parte de cero):**
   ```bash
   sudo apt update && sudo apt install -y apache2 apache2-utils nginx php8.4-fpm haproxy bind9 goaccess fail2ban nftables varnish
   # Configurar interfaces (scripts/asir-net-up.sh) y zona DNS (configs/bind9/)
   sudo named-checkconf && sudo named-checkzone asir.lan /var/lib/bind/db.asir.lan && sudo systemctl restart bind9
   ```
2. **Activación de módulos y sitios Apache:**
   ```bash
   sudo a2enmod rewrite headers ssl status userdir remoteip
   sudo a2dismod autoindex
   # Copiar configs/apache2/* a /etc/apache2/ y crear directorios /var/www/* y /srv/documentacion
   sudo a2enconf servername remoteip log-tiempos
   sudo a2ensite 000-neutro 005-web-apache 006-www-backend 010-web1 015-web1-ssl 020-web2 025-web2-ssl 030-panel8080
   sudo apache2ctl -t && sudo systemctl reload apache2
   ```
3. **Configuración Nginx, HAProxy, Varnish y Fail2ban:**
   ```bash
   # Copiar configs/nginx/*, configs/haproxy/haproxy.cfg, configs/varnish/default.vcl y configs/fail2ban/*
   sudo nginx -t && sudo systemctl reload nginx
   sudo haproxy -c -f /etc/haproxy/haproxy.cfg && sudo systemctl restart haproxy
   sudo systemctl enable --now varnish fail2ban nftables
   ```
4. **Cliente (confianza de CA y monitorización):**
   ```bash
   sudo cp asir-ca.crt /usr/local/share/ca-certificates/ && sudo update-ca-certificates
   # Copiar scripts/check_web.sh a /usr/local/bin/ y scripts/check-web.{service,timer} a /etc/systemd/system/
   sudo systemctl daemon-reload && sudo systemctl enable --now check-web.timer
   ```

### 7.5 Configuración justificada (ficheros versionados sin secretos)
Todos los ficheros completos se encuentran en el directorio [configs/](configs/) y [scripts/](scripts/):
- **Apache ([configs/apache2/](configs/apache2/)):**
  - [ports.conf](configs/apache2/ports.conf): vincula Apache solo a `192.168.10.20` (`80`, `443`, `8080`) para convivir con Nginx y HAProxy.
  - [000-neutro.conf](configs/apache2/000-neutro.conf): evita filtrar sitios reales si falta `Host`.
  - [security.conf](configs/apache2/security.conf): `ServerTokens Prod`, `ServerSignature Off`, `TraceEnable Off`.
  - [remoteip.conf](configs/apache2/remoteip.conf): usa `RemoteIPInternalProxy` para aceptar cabeceras `X-Forwarded-For` de proxies en red privada `192.168.10.0/24`.
  - [log-tiempos.conf](configs/apache2/log-tiempos.conf): usa `%a` (IP real) y `%D` (microsegundos).
  - [015-web1-ssl.conf](configs/apache2/015-web1-ssl.conf) y [025-web2-ssl.conf](configs/apache2/025-web2-ssl.conf): TLS 1.2/1.3, HSTS, cabeceras de seguridad, alias, reescritura, autenticación y `.htaccess` en `/proyectos/`.
- **Nginx ([configs/nginx/](configs/nginx/)):**
  - [000-default-444](configs/nginx/000-default-444): cierra peticiones sin `server_name` válido.
  - [intranet](configs/nginx/intranet): redirección `301` HTTPS, `http2 on`, proxy inverso `^~ /legado/`, `/stats/` protegido con Basic, `/limitado` con `limit_req`, PHP-FPM.
  - [www-backend](configs/nginx/www-backend) y [log_tiempos.conf](configs/nginx/log_tiempos.conf): backend HTTP para HAProxy con `/salud` y `/nginx_status`.
- **Balanceo, caché, DNS y defensa:** [configs/haproxy/haproxy.cfg](configs/haproxy/haproxy.cfg), [configs/varnish/default.vcl](configs/varnish/default.vcl), [configs/bind9/db.asir.lan](configs/bind9/db.asir.lan), [configs/fail2ban/nginx-scan.conf](configs/fail2ban/nginx-scan.conf) y [configs/fail2ban/nginx-scan.local](configs/fail2ban/nginx-scan.local).

### 7.6 Seguridad (sin secretos en el repositorio)
> **Política de custodia de secretos:** Este documento y el repositorio Git **no** contienen claves privadas, contraseñas ni hashes.
- **Claves privadas y CA:** La clave raíz reside únicamente en `ca` (`/etc/ssl/asir-ca/asir-ca.key`, `root:root 600`). Las claves de servidor están en `/etc/ssl/private/*.key` (`root:root 600`) y el PEM combinado de HAProxy en `/etc/haproxy/certs/www.pem` (`root:root 600`).
- **Credenciales de acceso:** Los ficheros `/etc/apache2/.htpasswd`, `/etc/apache2/.htdigest`, `/etc/apache2/.htgroups` y `/etc/nginx/.htpasswd` se custodian en el servidor (`root:www-data 640`). Las credenciales de `listen stats` en HAProxy se gestionan directamente en `/etc/haproxy/haproxy.cfg` en producción.
- **Caducidad y renovación:**
  - Certificados firmados manualmente con OpenSSL: validez `397` días (`Dec 14 2026` → `Jan 15 2028`). Renovación: generar nuevo CSR con la clave del servidor (o nueva clave), firmar en `ca` manteniendo el `.ext` con SAN, sustituir `.crt`/`.pem` y ejecutar `systemctl reload apache2 nginx haproxy`.
  - Certificados emitidos por `step-ca` ACME (`intranet`): renovación automática mediante `certbot renew` (`cron`/`systemd` timer) + *deploy hook* de recarga.
- **Endurecimiento TLS:** Solo TLS 1.2/1.3, *Forward Secrecy*, `SSLSessionTickets off`, HSTS `max-age=63072000`, `nosniff`, `SAMEORIGIN`.

### 7.7 Pruebas de verificación
Checklist mínimo tras cualquier cambio o despliegue:
1. `sudo apache2ctl -t && sudo nginx -t && sudo haproxy -c -f /etc/haproxy/haproxy.cfg` → todos `OK`.
2. `sudo ss -tlnp | grep -E ':(53|80|443|6081|8080|8404)\b'` → cada servicio en su IP esperada.
3. `/usr/local/bin/check_web.sh` desde `cliente` → todas las URLs `HTTP 200` y código de retorno `0`.
4. `openssl s_client -connect www.asir.lan:443 -servername www.asir.lan </dev/null | grep 'Verify return code'` → `0 (ok)`.
5. `curl -sI https://web1.asir.lan/ | grep -i strict-transport-security` → `max-age=63072000`.
6. Bucle de 4 peticiones a `https://www.asir.lan/` → alternancia `Apache` / `Nginx`.

### 7.8 Operación
- **Arranque, parada y recarga sin corte:**
  - Validar siempre antes (`apache2ctl -t`, `nginx -t`, `haproxy -c -f ...`).
  - Aplicar cambios con `sudo systemctl reload apache2 nginx` (sin cortar conexiones activas); usar `restart` únicamente tras cambiar MPM o puertos/sockets principales.
- **Rotación de logs:** Gestionada por `logrotate` mediante `/etc/logrotate.d/apache2` y `/etc/logrotate.d/nginx` (rotación diaria/semanal con compresión y `postrotate` vía `reload`). Regenerar informe GoAccess periódicamente o tras la rotación.
- **Monitorización:** `check-web.timer` ejecuta `check_web.sh` cada 5 min volcando en `/var/log/check_web.log`; métricas en tiempo real en `/server-status`, `/nginx_status` y `:8404/stats`.
- **Copias de seguridad:** Backup diario recomendado de `/etc/apache2`, `/etc/nginx`, `/etc/haproxy`, `/etc/varnish`, `/etc/fail2ban`, `/etc/bind`, `/etc/ssl/asir-ca`, `/etc/ssl/private` (cifrado) y `/var/www` + `/srv/documentacion`:
  ```bash
  sudo tar -czf /var/backups/web-platform-$(date +%F).tar.gz /etc/apache2 /etc/nginx /etc/haproxy /etc/varnish /etc/fail2ban /etc/ssl/asir-ca /var/www /srv/documentacion
  ```

### 7.9 Resolución de incidencias
Tabla de referencia rápida (ampliada con evidencias reales en [T6.4](#64-diagnóstico-y-resolución-de-incidencias)):

| Síntoma | Comprobación inmediata | Solución habitual |
| :--- | :--- | :--- |
| `403 Forbidden` en sitio nuevo | `tail /var/log/apache2/*error.log` (`AH01630` / `AH00132`) | Añadir `Require all granted`, revisar `Options -Indexes` o permisos `644`/`755` para `www-data` |
| `404` en Nginx usando `alias` | `tail /var/log/nginx/*error.log` (`open() ... failed`) | Igualar barra final `/` en `location` y `alias`, o usar `^~` frente a regex |
| `502 Bad Gateway` | `error.log` (`Connection refused`) y `systemctl status` | Levantar *backend* (`php8.4-fpm`, `apache2`) o corregir IP/puerto en `proxy_pass` / `haproxy.cfg` |
| `504 Gateway Timeout` | `error.log` (`upstream timed out`) y columna `urt=` | Revisar cuello de botella del *backend* o ampliar `proxy_read_timeout` / `timeout server` |
| Aviso de certificado en cliente | `openssl s_client -connect ... -servername ...` | Verificar SAN, instalar `asir-ca.crt` en cliente o servir `fullchain` (con intermedia) |
| El servicio no recarga tras editar | `apache2ctl -t`, `nginx -t`, `journalctl -xeu <svc>` | Corregir sintaxis o liberar puerto ocupado (`ss -tlnp`) antes de reiniciar |
| Escaneo masivo de `404` | `awk '$9==404'`, `fail2ban-client status nginx-scan` | Verificar `fail2ban` + `nftables` activos y confirmar umbral `limit_req` |

### 7.10 Recomendaciones de uso
- **Para usuarios:**
  - Acceder siempre mediante los nombres DNS oficiales (`https://web1.asir.lan`, `https://web2.asir.lan`, `https://intranet.asir.lan`, `https://www.asir.lan`) y nunca por IP directa.
  - Utilizar las credenciales personales asignadas en `/privado/`, `/admin/` y `/stats/`; no compartir contraseñas.
  - Si aparece un aviso de certificado desconocido, **no ignorar ni añadir excepciones manuales** sin verificar primero que la CA raíz `ASIR Root CA` está instalada en el sistema y en Firefox; si el error persiste, avisar a administración.
- **Para administradores:**
  - Validar siempre con `apache2ctl -t`, `nginx -t` o `haproxy -c -f` antes de cualquier `reload`.
  - Realizar cambios de sitios virtuales en `sites-available/` (habilitando con `a2ensite` o enlace simbólico) y nunca editar en producción sin copia previa ni sin versionar en Git.
  - Mantener `AllowOverride None` salvo excepción justificada (`/proyectos/`), no exponer nunca `/server-status`, `/nginx_status` ni `:8404/stats` fuera de la LAN, y jamás subir claves `.key`, `.pem` ni `.htpasswd` al repositorio.

### 7.11 Historial de cambios y verificación de reproducibilidad
| Fecha | Versión | Cambios principales |
| :--- | :--- | :--- |
| `2026-12-04` | `1.0` | Despliegue base en AWS (`servidor`/`cliente`), túnel `tun0`, DNS BIND9 y ejecución de T1–T3. |
| `2026-12-14` | `1.1` | Implementación de T4 (CA propia, TLS endurecido, `step-ca` ACME + `certbot`). |
| `2026-12-14` | `1.2` | Implementación de T5 (`/legado/` + `mod_remoteip`, HAProxy + cookie `SRV`, monitores, `check_web.sh`, `ab` P1–P6 con Varnish), T6 (`tiempos`, `awk`, GoAccess, 6 incidencias, `fail2ban` + `nftables` + `limit_req`) y T7 (documento de servicio). |

**Validación de reproducibilidad:** Todos los ficheros de configuración, scripts y comandos de este documento han sido ejecutados y verificados en vivo entre `cliente` y `servidor`, corrigiendo durante la validación cuatro puntos críticos ya incorporados en la guía: (1) uso de `RemoteIPInternalProxy` en lugar de `RemoteIPTrustedProxy` para redes RFC 1918; (2) modificador `^~` en `location ^~ /legado/` para evitar colisión con `~ \.php$`; (3) instalación explícita de `nftables` en Debian 13 cloud para la acción de `fail2ban`; y (4) uso de `try_files` en `/limitado` para que `limit_req` actúe antes que un `return`. *(Nota: queda pendiente la prueba externa cronometrada de 30 minutos por un compañero sobre una VM limpia).*

---

## Apéndice A — Ficheros de configuración y scripts completos

### Apache `ports.conf`

```apache
Listen 192.168.10.20:80
Listen 192.168.10.20:8080

<IfModule ssl_module>
    Listen 192.168.10.20:443
</IfModule>

<IfModule mod_gnutls.c>
    Listen 192.168.10.20:443
</IfModule>
```

### Apache `conf-available/servername.conf`

```apache
ServerName web-apache.asir.lan
```

### Apache `conf-available/security.conf`

```apache
# Changing the following options will not really affect the security of the
# server, but might make attacks slightly more difficult in some cases.

#
# ServerTokens
# This directive configures what you return as the Server HTTP response
# Header. The default is 'Full' which sends information about the OS-Type
# and compiled in modules.
# Set to one of:  Full | OS | Minimal | Minor | Major | Prod
# where Full conveys the most information, and Prod the least.
#ServerTokens Minimal
ServerTokens Prod
#ServerTokens Full

#
# Optionally add a line containing the server version and virtual host
# name to server-generated pages (internal error documents, FTP directory
# listings, mod_status and mod_info output etc., but not CGI generated
# documents or custom error documents).
# Set to "EMail" to also include a mailto: link to the ServerAdmin.
# Set to one of:  On | Off | EMail
#ServerSignature Off
ServerSignature Off

#
# Allow TRACE method
#
# Set to "extended" to also reflect the request body (only for testing and
# diagnostic purposes).
#
# Set to one of:  On | Off | extended
TraceEnable Off
#TraceEnable On

#
# Forbid access to version control directories
#
# If you use version control systems in your document root, you should
# probably deny access to their directories.
#
# Examples:
#
#RedirectMatch 404 /\.git
#RedirectMatch 404 /\.svn

#
# Setting this header will prevent MSIE from interpreting files as something
# else than declared by the content type in the HTTP headers.
# Requires mod_headers to be enabled.
#
#Header set X-Content-Type-Options: "nosniff"

#
# Setting this header will prevent other sites from embedding pages from this
# site as frames. This defends against clickjacking attacks.
# Requires mod_headers to be enabled.
#
#Header set Content-Security-Policy "frame-ancestors 'self';"
```

### Apache `conf-available/remoteip.conf`

```apache
RemoteIPHeader X-Forwarded-For
RemoteIPInternalProxy 192.168.10.21 192.168.10.25
```

### Apache `conf-available/log-tiempos.conf`

```apache
LogFormat "%a %l %u %t \"%r\" %>s %O %D \"%{Referer}i\" \"%{User-Agent}i\"" tiempos
```

### Apache `mods-available/status.conf`

```apache
<Location /server-status>
    SetHandler server-status
    Require ip 127.0.0.1 192.168.10.0/24
</Location>
ExtendedStatus On
<IfModule mod_proxy.c>
    ProxyStatus On
</IfModule>
```

### Apache `sites-available/000-neutro.conf`

```apache
<VirtualHost 192.168.10.20:80>
    ServerName default.invalid
    DocumentRoot /var/www/neutro

    ErrorLog ${APACHE_LOG_DIR}/neutro_error.log
    CustomLog ${APACHE_LOG_DIR}/neutro_access.log combined

    <Directory /var/www/neutro>
        Options -Indexes
        AllowOverride None
        Require all granted
    </Directory>
</VirtualHost>
```

### Apache `sites-available/005-web-apache.conf`

```apache
<VirtualHost 192.168.10.20:80>
    ServerName web-apache.asir.lan
    ServerAlias intranet.asir.lan
    DocumentRoot /var/www/html

    ErrorLog ${APACHE_LOG_DIR}/web_apache_error.log
    CustomLog ${APACHE_LOG_DIR}/web_apache_access.log tiempos

    <Directory /var/www/html>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>
</VirtualHost>
```

### Apache `sites-available/006-www-backend.conf`

```apache
<VirtualHost 192.168.10.20:80>
    ServerName www.asir.lan
    DocumentRoot /var/www/www-apache

    ErrorLog ${APACHE_LOG_DIR}/www_apache_error.log
    CustomLog ${APACHE_LOG_DIR}/www_apache_access.log tiempos

    <Directory /var/www/www-apache>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>
</VirtualHost>
```

### Apache `sites-available/010-web1.conf`

```apache
<VirtualHost 192.168.10.20:80>
    ServerName web1.asir.lan
    ServerAlias www.web1.asir.lan
    Redirect permanent / https://web1.asir.lan/
</VirtualHost>
```

### Apache `sites-available/015-web1-ssl.conf`

```apache
<VirtualHost 192.168.10.20:443>
    ServerName web1.asir.lan
    ServerAlias www.web1.asir.lan
    DocumentRoot /var/www/web1

    ErrorLog ${APACHE_LOG_DIR}/web1_ssl_error.log
    CustomLog ${APACHE_LOG_DIR}/web1_ssl_access.log tiempos

    SSLEngine on
    SSLProtocol -all +TLSv1.2 +TLSv1.3
    SSLHonorCipherOrder off
    SSLSessionTickets off
    SSLCertificateFile      /etc/ssl/certs/web1.crt
    SSLCertificateKeyFile   /etc/ssl/private/web1.key
    SSLCACertificateFile    /etc/ssl/asir-ca/asir-ca.crt

    Header always set Strict-Transport-Security "max-age=63072000"
    Header always set X-Content-Type-Options "nosniff"
    Header always set X-Frame-Options "SAMEORIGIN"
    Header always set Referrer-Policy "strict-origin-when-cross-origin"

    Alias /docs /srv/documentacion
    <Directory /srv/documentacion>
        Options -Indexes
        Require all granted
    </Directory>

    Redirect permanent /viejo https://web1.asir.lan/nuevo
    RewriteEngine On
    RewriteRule ^/?articulo/([0-9]+)$ /articulo.php?id=$1 [L]

    <Directory /var/www/web1>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>

    <Directory /var/www/web1/privado>
        AuthType Basic
        AuthName "Zona privada"
        AuthBasicProvider file
        AuthUserFile /etc/apache2/.htpasswd
        Require valid-user
    </Directory>

    <Directory /var/www/web1/digest>
        AuthType Digest
        AuthName "Zona privada"
        AuthDigestProvider file
        AuthUserFile /etc/apache2/.htdigest
        Require valid-user
    </Directory>

    <Directory /var/www/web1/lan>
        Require ip 192.168.10.0/24
    </Directory>

    <Directory /var/www/web1/mixto>
        AuthType Basic
        AuthName "Zona mixta"
        AuthBasicProvider file
        AuthUserFile /etc/apache2/.htpasswd
        <RequireAny>
            Require ip 192.168.10.0/24
            Require valid-user
        </RequireAny>
    </Directory>

    <Directory /var/www/web1/grupo>
        AuthType Basic
        AuthName "Solo profes"
        AuthBasicProvider file
        AuthUserFile /etc/apache2/.htpasswd
        AuthGroupFile /etc/apache2/.htgroups
        Require group profes
    </Directory>

    <Directory /var/www/web1/proyectos>
        Options -Indexes +FollowSymLinks
        AllowOverride AuthConfig
        Require all granted
    </Directory>
</VirtualHost>
```

### Apache `sites-available/020-web2.conf`

```apache
<VirtualHost 192.168.10.20:80>
    ServerName web2.asir.lan
    Redirect permanent / https://web2.asir.lan/
</VirtualHost>
```

### Apache `sites-available/025-web2-ssl.conf`

```apache
<VirtualHost 192.168.10.20:443>
    ServerName web2.asir.lan
    DocumentRoot /var/www/web2

    ErrorLog ${APACHE_LOG_DIR}/web2_ssl_error.log
    CustomLog ${APACHE_LOG_DIR}/web2_ssl_access.log tiempos

    SSLEngine on
    SSLProtocol -all +TLSv1.2 +TLSv1.3
    SSLHonorCipherOrder off
    SSLSessionTickets off
    SSLCertificateFile      /etc/ssl/certs/web2.crt
    SSLCertificateKeyFile   /etc/ssl/private/web2.key
    SSLCACertificateFile    /etc/ssl/asir-ca/asir-ca.crt

    Header always set Strict-Transport-Security "max-age=63072000"
    Header always set X-Content-Type-Options "nosniff"
    Header always set X-Frame-Options "SAMEORIGIN"
    Header always set Referrer-Policy "strict-origin-when-cross-origin"

    <Directory /var/www/web2>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>
</VirtualHost>
```

### Apache `sites-available/030-panel8080.conf`

```apache
<VirtualHost 192.168.10.20:8080>
    ServerName web-apache.asir.lan
    DocumentRoot /var/www/panel

    ErrorLog ${APACHE_LOG_DIR}/panel8080_error.log
    CustomLog ${APACHE_LOG_DIR}/panel8080_access.log combined

    <Directory /var/www/panel>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require ip 192.168.10.0/24
    </Directory>
</VirtualHost>
```

### Nginx `nginx.conf`

```nginx
user www-data;
worker_processes auto;
worker_cpu_affinity auto;
pid /run/nginx.pid;
error_log /var/log/nginx/error.log;
include /etc/nginx/modules-enabled/*.conf;

events {
	worker_connections 768;
	# multi_accept on;
}

http {

	##
	# Basic Settings
	##

	sendfile on;
	tcp_nopush on;
	types_hash_max_size 2048;
	server_tokens off; # Recommended practice is to turn this off

	# server_names_hash_bucket_size 64;
	# server_name_in_redirect off;

	include /etc/nginx/mime.types;
	default_type application/octet-stream;

	##
	# SSL Settings
	##

	ssl_protocols TLSv1.2 TLSv1.3; # Dropping SSLv3 (POODLE), TLS 1.0, 1.1
	ssl_prefer_server_ciphers off; # Don't force server cipher order.

	##
	# Logging Settings
	##

	access_log /var/log/nginx/access.log;

	##
	# Gzip Settings
	##

	gzip on;

	# gzip_vary on;
	# gzip_proxied any;
	# gzip_comp_level 6;
	# gzip_buffers 16 8k;
	# gzip_http_version 1.1;
	# gzip_types text/plain text/css application/json application/javascript text/xml application/xml application/xml+rss text/javascript;

	##
	# Virtual Host Configs
	##

	include /etc/nginx/conf.d/*.conf;
	include /etc/nginx/sites-enabled/*;
}


#mail {
#	# See sample authentication script at:
#	# http://wiki.nginx.org/ImapAuthenticateWithApachePhpScript
#
#	# auth_http localhost/auth.php;
#	# pop3_capabilities "TOP" "USER";
#	# imap_capabilities "IMAP4rev1" "UIDPLUS";
#
#	server {
#		listen     localhost:110;
#		protocol   pop3;
#		proxy      on;
#	}
#
#	server {
#		listen     localhost:143;
#		protocol   imap;
#		proxy      on;
#	}
#}
```

### Nginx `conf.d/log_tiempos.conf`

```nginx
log_format tiempos '$remote_addr - $remote_user [$time_local] "$request" '
                   '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
                   'rt=$request_time urt=$upstream_response_time';
limit_req_zone $binary_remote_addr zone=scanlimit:10m rate=5r/m;
```

### Nginx `sites-available/000-default-444`

```nginx
server {
    listen 192.168.10.21:80 default_server;
    server_name _;
    return 444;
}
```

### Nginx `sites-available/intranet`

```nginx
server {
    listen 192.168.10.21:80;
    server_name intranet.asir.lan;

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/intranet;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 192.168.10.21:443 ssl;
    http2 on;
    server_name intranet.asir.lan;

    root /var/www/intranet;
    index index.html;

    ssl_certificate     /etc/ssl/certs/intranet-fullchain.crt;
    ssl_certificate_key /etc/ssl/private/intranet.key;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_tickets off;

    add_header Strict-Transport-Security "max-age=63072000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    access_log /var/log/nginx/intranet_access.log tiempos;
    error_log  /var/log/nginx/intranet_error.log warn;

    location /docs/ {
        alias /srv/documentacion/;
    }

    location = /viejo {
        return 301 https://$host/nuevo;
    }

    rewrite ^/articulo/([0-9]+)$ /articulo.php?id=$1 last;

    location ^~ /legado/ {
        proxy_pass http://192.168.10.20/;
        proxy_bind 192.168.10.21;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location = /nginx_status {
        stub_status;
        allow 127.0.0.1;
        allow 192.168.10.0/24;
        deny all;
    }

    location /admin/ {
        satisfy all;
        allow 192.168.10.0/24;
        deny all;
        auth_basic "Administracion";
        auth_basic_user_file /etc/nginx/.htpasswd;
    }

    location /stats/ {
        auth_basic "Estadisticas GoAccess";
        auth_basic_user_file /etc/nginx/.htpasswd;
        try_files $uri $uri/ =404;
    }

    location = /limitado {
        limit_req zone=scanlimit burst=2 nodelay;
        limit_req_status 429;
        try_files /limitado.html =404;
    }

    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }

    location / {
        try_files $uri $uri/ =404;
    }
}
```

### Nginx `sites-available/www-backend`

```nginx
server {
    listen 192.168.10.21:80;
    server_name www.asir.lan web-nginx.asir.lan;

    root /var/www/www-nginx;
    index index.html;

    access_log /var/log/nginx/www_nginx_access.log tiempos;
    error_log  /var/log/nginx/www_nginx_error.log warn;

    location = /nginx_status {
        stub_status;
        allow 127.0.0.1;
        allow 192.168.10.0/24;
        deny all;
    }

    location / {
        try_files $uri $uri/ =404;
    }
}
```

### HAProxy `haproxy.cfg` (saneado)

```haproxy
global
    log /dev/log local0
    log /dev/log local1 notice
    chroot /var/lib/haproxy
    stats socket /run/haproxy/admin.sock mode 660 level admin
    stats timeout 30s
    user haproxy
    group haproxy
    daemon

    ca-base /etc/ssl/certs
    crt-base /etc/ssl/private

    ssl-default-bind-ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305
    ssl-default-bind-ciphersuites TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256
    ssl-default-bind-options ssl-min-ver TLSv1.2 no-tls-tickets

defaults
    log     global
    mode    http
    option  httplog
    option  dontlognull
    option  redispatch
    retries 3
    timeout connect 5000
    timeout client  50000
    timeout server  50000
    errorfile 400 /etc/haproxy/errors/400.http
    errorfile 403 /etc/haproxy/errors/403.http
    errorfile 408 /etc/haproxy/errors/408.http
    errorfile 500 /etc/haproxy/errors/500.http
    errorfile 502 /etc/haproxy/errors/502.http
    errorfile 503 /etc/haproxy/errors/503.http
    errorfile 504 /etc/haproxy/errors/504.http

frontend fe_web
    bind 192.168.10.25:80
    bind 192.168.10.25:443 ssl crt /etc/haproxy/certs/www.pem alpn h2,http/1.1
    http-request redirect scheme https code 301 unless { ssl_fc }
    http-request set-header X-Forwarded-Proto https if { ssl_fc }
    option forwardfor
    http-response set-header Strict-Transport-Security "max-age=63072000" if { ssl_fc }
    default_backend be_web

backend be_web
    balance roundrobin
    option httpchk
    http-check send meth GET uri /salud ver HTTP/1.1 hdr Host www.asir.lan
    cookie SRV insert indirect nocache
    server apache 192.168.10.20:80 source 192.168.10.25 check inter 1s fall 2 rise 2 cookie a
    server nginx  192.168.10.21:80 source 192.168.10.25 check inter 1s fall 2 rise 2 cookie n

listen stats
    bind 192.168.10.25:8404
    stats enable
    stats uri /stats
    stats auth admin:<CAMBIAR_PASSWORD>
```

### Varnish `default.vcl`

```vcl
vcl 4.1;

backend default {
    .host = "192.168.10.20";
    .port = "80";
}

sub vcl_deliver {
    if (obj.hits > 0) {
        set resp.http.X-Cache = "HIT";
    } else {
        set resp.http.X-Cache = "MISS";
    }
}
```

### BIND9 `named.conf.local`

```bind
zone "asir.lan" {
    type master;
    file "/var/lib/bind/db.asir.lan";
};

zone "10.168.192.in-addr.arpa" {
    type master;
    file "/var/lib/bind/db.10.168.192";
};
```

### BIND9 `db.asir.lan`

```dns
$TTL 3600
@   IN  SOA dns1.asir.lan. admin.asir.lan. (
        2026120401 ; serial
        3600       ; refresh
        900        ; retry
        1209600    ; expire
        3600 )     ; minimum
;
@           IN  NS      dns1.asir.lan.
;
router      IN  A       192.168.10.1
dns1        IN  A       192.168.10.10
web-apache  IN  A       192.168.10.20
web-nginx   IN  A       192.168.10.21
lb          IN  A       192.168.10.25
ca          IN  A       192.168.10.30
cliente     IN  A       192.168.10.50
web1        IN  CNAME   web-apache
web2        IN  CNAME   web-apache
intranet    IN  CNAME   web-nginx
www         IN  CNAME   lb
```

### Fail2ban `filter.d/nginx-scan.conf`

```ini
[Definition]
failregex = ^<HOST> - \S+ \[.*?\] "(GET|POST|HEAD) /(\.env|wp-login\.php|xmlrpc\.php|phpmyadmin|admin\.php)[^"]*" (404|403)
ignoreregex =
```

### Fail2ban `jail.d/nginx-scan.local`

```ini
[nginx-scan]
enabled  = true
port     = http,https
filter   = nginx-scan
logpath  = /var/log/nginx/intranet_access.log
           /var/log/nginx/www_nginx_access.log
maxretry = 5
findtime = 60
bantime  = 120
```

### Script `/usr/local/bin/check_web.sh`

```bash
#!/usr/bin/env bash
set -u

URLS=(
    "http://web-apache.asir.lan/"
    "https://web1.asir.lan/"
    "https://web2.asir.lan/"
    "https://intranet.asir.lan/"
    "https://www.asir.lan/"
    "http://web-apache.asir.lan:8080/"
)

if [ "$#" -gt 0 ]; then
    URLS=("$@")
fi

FAIL=0
TS=$(date '+%Y-%m-%d %H:%M:%S')

for url in "${URLS[@]}"; do
    read -r code ttotal <<< "$(curl -s -o /dev/null -m 5 -w '%{http_code} %{time_total}' "$url" || echo '000 0.000000')"
    if [ "$code" -ge 200 ] && [ "$code" -lt 400 ]; then
        printf '[%s] OK   %s -> HTTP %s time_total=%ss\n' "$TS" "$url" "$code" "$ttotal"
    else
        printf '[%s] FAIL %s -> HTTP %s time_total=%ss\n' "$TS" "$url" "$code" "$ttotal"
        FAIL=1
    fi
done

exit "$FAIL"
```

### Systemd `check-web.service`

```ini
[Unit]
Description=Monitorizacion activa de URLs web de asir.lan
After=network-online.target asir-tunnel.service

[Service]
Type=oneshot
ExecStart=/bin/bash -c '/usr/local/bin/check_web.sh >> /var/log/check_web.log 2>&1'
```

### Systemd `check-web.timer`

```ini
[Unit]
Description=Ejecutar check_web.sh cada 5 minutos

[Timer]
OnBootSec=1min
OnUnitActiveSec=5min
Persistent=true

[Install]
WantedBy=timers.target
```
