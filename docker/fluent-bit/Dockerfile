# Optional logs profile image. Inputs and webhook output land in P5.
# Default compose profile does not build or start this service.

FROM fluent/fluent-bit:3.2.2
COPY config/fluent-bit/fluent-bit.conf /fluent-bit/etc/fluent-bit.conf
COPY config/fluent-bit/parsers.conf /fluent-bit/etc/parsers.conf
