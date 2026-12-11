# https://github.com/njmittet/alpine-activemq/blob/master/Dockerfile
FROM alpine:3.24

ENV OPENJDK_VERSION=11
# Tracked on Maven Central: archive.apache.org's listing page doesn't parse as
# HTML for Renovate, so it never saw a release. ActiveMQ 6.x needs Java 17.
# renovate: datasource=maven depName=apache-activemq packageName=org.apache.activemq:apache-activemq
ENV ACTIVEMQ_VERSION=5.18.5

# which ports...?
#EXPOSE 1883 5672 8161 61613 61614 61616
EXPOSE 8161 61613 61616


# Update packages and install tools
RUN apk add --no-cache \
    curl \
    openjdk${OPENJDK_VERSION}-jre-headless

# NOTE: need to set JAVA_HOME, otherwise it won't be able to find the javadoc binary
ENV JAVA_HOME="/usr/lib/jvm/java-${OPENJDK_VERSION}-openjdk"
ENV PATH="${JAVA_HOME}/bin:${PATH}"

# Run non privileged
RUN addgroup --system activemq \
  && adduser --system activemq activemq

RUN curl --silent --fail -OL https://archive.apache.org/dist/activemq/${ACTIVEMQ_VERSION}/apache-activemq-${ACTIVEMQ_VERSION}-bin.tar.gz \
  && tar -zxvf apache-activemq-${ACTIVEMQ_VERSION}-bin.tar.gz -C /opt \
  && ln -s /opt/apache-activemq-${ACTIVEMQ_VERSION} /opt/activemq \
  && sed -i 's/127.0.0.1/0.0.0.0/g' /opt/activemq/conf/jetty.xml \
  && chown -R activemq:activemq /opt/apache-activemq-${ACTIVEMQ_VERSION} /opt/activemq \
  && rm /apache-activemq-${ACTIVEMQ_VERSION}-bin.tar.gz

COPY --chown=activemq:activemq activemq.xml /opt/activemq/conf/

# renovate: datasource=github-release-attachments depName=prometheus/jmx_exporter
ARG JMX_EXPORTER_VERSION=1.7.0
ARG JMX_EXPORTER_DIGEST=sha256:0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9
WORKDIR /jmx
ADD \
  --link \
  --chmod=644 \
  --checksum=$JMX_EXPORTER_DIGEST \
  https://github.com/prometheus/jmx_exporter/releases/download/$JMX_EXPORTER_VERSION/jmx_prometheus_javaagent-$JMX_EXPORTER_VERSION.jar jmx_prometheus_javaagent.jar
COPY --chmod=644 jmx.yml ./

ENV JMX_OPT="-javaagent:/jmx/jmx_prometheus_javaagent.jar=3001:/jmx/jmx.yml"
ENV ACTIVEMQ_OPTS="${JMX_OPT}"

USER activemq

WORKDIR /opt/activemq

COPY healthcheck.sh /bin/
HEALTHCHECK --interval=10s --timeout=10s --start-period=5s --retries=3 \
  CMD [ "/bin/healthcheck.sh" ]

CMD ["bin/activemq", "console"]

# --------------------------------------
# Package manifest: prints every installed package to the build log as
#   DGI-PKG <arch> <type> <name> <version>
# so security checks can read versions from the image build's job log.
# deb lines add the source package and source version, apk lines the origin
# (CVE databases index distro packages by source name); a jar whose file name
# has no version adds Implementation-Version/Bundle-Version from its manifest.
# Keep this as the last step of the final stage.
# --------------------------------------
RUN a=$(uname -m); \
  awk -v a="$a" '/^P:/{p=substr($0,3)} /^V:/{v=substr($0,3)} /^o:/{o=substr($0,3)} /^$/{if (p != "") print "DGI-PKG", a, "apk", p, v, o; p = v = o = ""} END{if (p != "") print "DGI-PKG", a, "apk", p, v, o}' /lib/apk/db/installed; \
  find / -xdev -name '*.jar' 2>/dev/null | while read -r f; do \
    v=; case "${f##*/}" in *-[0-9]*.jar) ;; *) v=$( ( \
      unzip -p "$f" META-INF/MANIFEST.MF || /tmp/dgi-bb/busybox unzip -p "$f" META-INF/MANIFEST.MF || \
      python3 -c 'import sys, zipfile; sys.stdout.write(zipfile.ZipFile(sys.argv[1]).read("META-INF/MANIFEST.MF").decode("latin-1"))' "$f" || \
      (d=$(mktemp -d) && cd "$d" && jar xf "$f" META-INF/MANIFEST.MF && cat META-INF/MANIFEST.MF; rm -rf "$d") \
      ) 2>/dev/null | tr -d '\r' | awk -F': *' '$1 == "Implementation-Version" && i == "" {i = $2} $1 == "Bundle-Version" && b == "" {b = $2} END {v = (i != "" ? i : b); split(v, t, " "); print t[1]}' );; esac; \
    echo "DGI-PKG $a jar $f${v:+ $v}"; \
  done; \
  j=${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")}; \
  [ -f "$j/release" ] && (. "$j/release"; echo "DGI-PKG $a jdk $j ${JAVA_RUNTIME_VERSION:-$JAVA_VERSION} $(echo "${IMPLEMENTOR_VERSION:-$IMPLEMENTOR}" | tr ' ' _)"); \
  true
