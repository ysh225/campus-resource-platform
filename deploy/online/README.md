# 线上发布与回滚

本目录对应 REL-01 至 REL-03。构建端从指定 Git 版本导出源码，生成四个业务与平台服务 JAR、迁移程序、前端静态文件、Compose 清单、冒烟脚本和版本信息。测试与生产使用同一份发布包。

## 构建发布包

在仓库根目录使用 Bash、Git、Docker、Node.js 22、npm、Python 3 和 `sha256sum`。先核对目标提交的构建与测试结果。以下命令以首次发布的标签为例，输出目录放在仓库外。

```bash
ref=v1.0.0
sha=$(git rev-parse "$ref^{commit}")
deploy/online/package.sh "$ref" ../campus-releases '座位预约、整教室审批与维修联动，数据库 V24'
```

构建使用 Java 21 的 Maven 容器，产物位于 `../campus-releases/$sha/`。每个目录对应一个完整提交号。将目录按原名复制到服务器的 `/opt/campus/releases/`，同一版本只上传一次。保留上一份已验收的目录供回退。运行中的服务通过只读挂载使用发布文件。

## 准备服务器

使用 Linux、Docker Engine、支持 `!reset` 的 Compose、Python 3、Bash、flock、OpenSSL、curl 和 Nginx。将本目录中的运行脚本与配置复制到主机。以下命令在项目根目录、具备 Docker 和系统配置权限的终端执行。

```bash
install -d -m 750 /opt/campus/{ops,releases,shared,backups}
install -m 750 deploy/online/campus /opt/campus/ops/
install -m 640 deploy/online/{runtime.yaml,verify-history.py} /opt/campus/ops/
docker pull postgres:16-alpine
docker pull eclipse-temurin:21-jre
docker pull nginx:stable-alpine
docker pull axllent/mailpit:v1.27.4
```

| 环境 | Compose 项目 | 回环网关 | 回环邮件界面 | 时间 |
| --- | --- | --- | --- | --- |
| 测试 | campus-test | 18190 | 18192 | 北京时间 2026-12-07 09:00 |
| 生产 | campus-prod | 18180 | 18182 | 校园时区的实际时间 |

两套环境各用独立网络、数据库卷、邮件卷和服务凭据。主机在 `shared/test` 与 `shared/prod` 下分别生成权限受限的 `service.env`。保留配置及对应数据卷。默认由内网 Mailpit 接收邮件，接入外部 SMTP 时在对应环境文件中配置根目录 README 所列的 SMTP 参数和实际收件地址。

## 测试验收与人工发布

在服务器上将 `sha` 设为要验收的 40 位提交号。部署锁覆盖数据库操作、切换和验收。测试脚本核验文件摘要、执行迁移、设置各服务的数据库权限，再启动整套服务。首次验收创建已签到的预约，后续检查复用该记录，另外验证目录维护、授权、整室占用、维修封锁、邮件及历史数据。

```bash
cd /opt/campus
ops/campus test verify "$sha"
ops/campus test status
```

首次初始化生产空库时，通过下列命令录入 11 个预置账号的统一初始密码。只在首次安装时执行。迁移容器使用已有的幂等种子程序创建账号和场地，每个账号独立加盐。初始化完成后脚本删除临时密码文件。后续发布沿用数据库内的密码和授权。

```bash
install -d -m 700 shared/prod
read -rs -p '初始密码 ' initial
(umask 077 && printf '%s' "$initial" > shared/prod/initial-password)
unset initial
```

审批人核对测试结果、提交号及变更内容后，在主机上执行发布命令。发布程序将测试通过记录与文件校验清单、运行配置绑定。首次初始化结束后，四个常驻服务均使用 `prod` 配置。

```bash
ops/campus prod publish "$sha" "--approve-$sha"
ops/campus prod status
```

`/health` 汇总各服务的就绪状态，`/version.json` 提供版本、提交号和变更说明。部署程序核对前端与各后端容器的版本标签后，更新 `shared/<环境>/current`、`previous` 和 `history`。发布和回退期间的 PostgreSQL 备份存放在 `backups/`。

## GitHub Actions 发布

推送 `develop` 后，`Build and test` 完成临时整栈检查，随后为最新提交构建发布包。受限 SSH 入口在主机校验 GitHub OIDC 签名、仓库、事件、工作流、分支及提交号。测试部署执行 `campus test verify`，保留数据库，运行各模块冒烟检查并核对历史记录。共享测试站位于 `/test/`，版本见 `/test/version.json`，生产入口为 `/`。两者使用不同会话名，测试代理只传递测试 Cookie。两个入口共用浏览器源，适用于同一团队的受信代码。

在 GitHub **Actions → Production release → Run workflow** 选择 `develop`，填入共享测试通过的最新 40 位提交号。默认 `preview` 只核验。授权审批人选 `publish` 并运行即批准该次发布。工作流核对对应 CI 的成功状态，主机要求全新手动触发、审批账号 ID 在许可名单内且提交号与测试站当前版本一致。复用测试包调用 `campus prod publish`，核对公网版本后记录 `prod-<提交号>` 标签。重试生产审批需要重新发起，发布记录保存在 Actions 和主机 `shared/run-<run_id>-<attempt>`。主机保留原有人工回退入口。

### 接入已有双环境主机

1. 在已验收的主机 `/opt/campus/ops` 安装经审阅的 `receive.py`、`test_delivery.py`、`install-delivery.sh`。用 Python 3.11 在 `/opt/campus/delivery-venv` 安装 PyJWT 和 cryptography。进入 ops 目录执行 `../delivery-venv/bin/python -m unittest test_delivery`。
2. 生成专用 Ed25519 密钥。以 root 运行 `bash /opt/campus/ops/install-delivery.sh /绝对路径/专用公钥 审批人数字ID ...`。脚本安装受限账号、固定命令和当前生产版 Compose、部署依赖与冒烟脚本的文件摘要。更改这些文件时，先独立审查并更新主机 `ops/trusted.json`，再部署。主机须能访问 GitHub Actions 的 OIDC 公钥端点。
3. 仓库 Actions Secret `CAMPUS_DELIVERY_KEY` 保存受限私钥。Actions Variables `CAMPUS_DELIVERY_HOST` 和 `CAMPUS_DELIVERY_HOST_KEY` 分别保存主机地址和经过核验的 Ed25519 known_hosts 行。运行器需能通过 SSH 连接主机。生产主机管理密钥留在运维端。
4. 安装下方 HTTPS 配置。检查共享测试部署日志和版本，执行一次生产 `preview`。上线前复核版本差异和数据库兼容性。

## HTTPS 入口

模板使用公网 IPv4、Nginx 和 Certbot 的 IP 证书。将 `PUBLIC_IP` 设为服务器公网 IPv4。先让 Nginx 在 80 端口提供 `/usr/share/nginx/html` 下的验证文件，再申请证书。示例使用安装在 `/opt/campus/acme` 虚拟环境中的 Certbot，主机保留一份默认网关配置。

```bash
/opt/campus/acme/bin/certbot certonly --preferred-profile shortlived \
  --webroot -w /usr/share/nginx/html --ip-address "$PUBLIC_IP"
install -m 644 deploy/online/test-locations.conf /etc/nginx/campus-test-locations.conf
sed "s/__PUBLIC_IP__/$PUBLIC_IP/g" deploy/online/nginx.conf.template > /etc/nginx/conf.d/campus.conf
nginx -t && systemctl reload nginx
install -D -m 750 deploy/online/reload-campus /etc/letsencrypt/renewal-hooks/deploy/reload-campus
install -m 644 deploy/online/campus-cert.{service,timer} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now campus-cert.timer
/opt/campus/acme/bin/certbot renew --dry-run
```

## 版本回退

V24 引入验收截止时间、调度员核验说明及独立评价。V23 的维修服务在完工时写入空截止时间，与新约束冲突。升级后如需回退，选择兼容 V24 的版本，先核对在途验收指令、维修封锁及补评记录。若必须恢复 V23，应先在隔离库验证备份恢复，并核对备份后新增的业务数据。

先核对旧版对当前数据库结构的兼容性。脚本保留当前数据库结构，备份后整体切回上一份应用。生产回退也需要人工批准。切换后复查健康状态、版本和已有业务记录。

```bash
cd /opt/campus
target=$(cat shared/prod/previous)
ops/campus prod rollback "$target" "--approve-$target"
ops/campus prod status
```

## 首次上线记录

2026 年 12 月 15 日，发布标签 [v1.0.0](https://github.com/ysh225/campus-resource-platform/tree/v1.0.0) 对应提交 `6558db98212910faddd4793cfa1fad82e5abd246`。[构建与整栈检查](https://github.com/ysh225/campus-resource-platform/actions/runs/49336927408)通过。生产库从空库迁移至 V23，初始化 3 栋楼、10 间教室和 66 个座位。公网验证覆盖 11 个账号登录、学生端三个业务入口、权限隔离及退出登录。

测试环境从 `5b15586` 的 V21 升级至 V23，随后执行 `6558db9 → 5b15586 → 6558db9` 的应用切换。每次均核对前端和四个后端服务的版本，以及已签到预约、已批准整室申请、已关闭维修工单。首次发布的存量目录依靠版本记录回退，新打包的目录同时生成 `SHA256SUMS`。
