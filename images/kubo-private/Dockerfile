FROM ipfs/kubo:latest

# Add our startup wrapper inside the image
COPY dynamic-start.sh /usr/local/bin/dynamic-start.sh
RUN chmod +x /usr/local/bin/dynamic-start.sh

ENTRYPOINT ["/bin/sh","/usr/local/bin/dynamic-start.sh"]
