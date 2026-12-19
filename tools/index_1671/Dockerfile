FROM trinity-local:janbuilder AS builder
COPY upstream.patch /tmp/
RUN cd /src && patch -F0 -p1 < /tmp/upstream.patch && cmake --build /build --parallel 4 && cmake --install /build
FROM trinity-local:pid-reader
COPY --from=builder /opt/swipl /opt/swipl
LABEL org.trinity.experimental.swipl-index="cbac036f6ec8b84564c4cc1f2f519ee74fce5d1f"
