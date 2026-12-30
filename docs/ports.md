# 维护 Linux 移植目录

`ports.json` 是可供下载页读取的索引。`ports` 下每项对应一个发行版。无人维护时用 `unclaimed`，有人认领且正在准备安装包时用 `pending`，有可下载的安装包时用 `available`。

认领时填写 GitHub 维护者和已验证的架构。发布后在 `packages` 登记 `nova_version`、`architecture`、`download_url` 和 `sha256`。版本与对应的 Release 一致，已有预发布包保留原有的 `-rc` 后缀。下载地址为可公开访问的 HTTPS 直链。

[upstream.json](../upstream.json) 固定共享代码的上游版本和市场提交。Linux 保留静态 CPU 后端、加载线程回收和自然码键表覆盖。

## 更新 Arch 安装包

1. 从两个平台共同发布的 tag 同步共享源码，更新 `upstream.json` 和 Nova 版本号。`upstream.json` 也记录用于同步校验器和测试插件的市场提交。
2. 在 GitHub Actions 手动运行 **Publish Arch Linux port** 并填写 Linux tag。正式版使用上游 tag，候选版可追加 `-rc.N`。测试版使用两端一致的 `-beta.N` tag。两种预发布都不会被标记为最新版。流程核对上游发布渠道、源码提交和市场校验器，使用 Arch x86_64 构建。在独立容器以普通用户重验安装、输入、设置和市场插件后，发布安装包和 `SHA256SUMS`。
3. 发布流程把已验收的安装包、`SHA256SUMS` 和独立安装脚本上传到阿里云 OSS。验证公开下载后，在 Release 说明加入镜像链接，并更新 `ports.json` 中的 `arch` 和 `arch-mirror`。
4. 检查仓库默认分支上的索引和官网链接。

## 中国大陆镜像

Release 中的 `install-arch-cn.sh` 自带版本及 HTTPS 镜像地址。从镜像下载脚本后运行 `bash install-arch-cn.sh`。它从同一个 OSS 目录取得安装包和校验文件，校验通过后运行包内安装器。

在 GitHub Actions 中配置 `NOVA_OSS_BUCKET`、`NOVA_OSS_REGION`、`NOVA_OSS_ENDPOINT` 和 `NOVA_MIRROR_BASE_URL` 四个变量。公开镜像地址以 `/nova-linux` 结尾。上传凭据使用 `NOVA_OSS_ACCESS_KEY_ID` 和 `NOVA_OSS_ACCESS_KEY_SECRET` 两个 Actions Secrets。镜像文件位于 bucket 的 `nova-linux/releases/` 下，仅这些需要公开的对象设为公共读取。

镜像已有的 Linux Release 时，在默认分支运行 **Publish Arch Linux port**，填写该 Release 的 tag 并选中 `mirror_existing`。流程会校验现有下载、上传镜像并更新说明和索引。

### Niri 独立包

`-niri.N` 后缀使用独立的镜像目录。普通发布索引和 GitHub Release 继续指向原有版本。按 [Niri 说明](niri.md) 在干净提交上构建和验证安装包后，从同一个提交导出配套源码，再运行镜像脚本。

```bash
version=v1.0.6.3-beta.14-niri.1
name=nova-linux-$version-source
git archive --prefix="$name/" --format=tar.gz -o ".build/dist/$name.tar.gz" HEAD
scripts/publish-arch-mirror.sh "$version" .build/dist
```

上传脚本读取上述四个变量和 `OSS_ACCESS_KEY_ID`、`OSS_ACCESS_KEY_SECRET` 环境变量。仅对明确指定的文件设公开读取，拒绝覆盖同名对象，再逐个从 HTTPS 地址下载核对。Niri 目录的校验文件按顺序列出安装包、源码包及下载脚本。
