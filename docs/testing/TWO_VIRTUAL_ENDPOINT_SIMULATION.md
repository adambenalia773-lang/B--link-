# Two virtual endpoint simulation

Run from the repository root after building:

```sh
python3 tests/sim/two_virtual_devices.py
```

The test starts two independent `blink` OS processes and uses distinct loopback endpoint
identities: receiver `127.0.0.3` and sender `127.0.0.2`. The receiver binds specifically
to the former; the sender binds to the latter. Datagrams travel through the host OS UDP
network stack. The script checks wrong-code rejection, encrypted file transfer, endpoint
pinning, replay/tamper/plaintext rejection, and a second fresh-handshake session. SHA-256
hashes are printed for both sent and received files.

This is stronger than a same-process unit test and proves that separate processes can
communicate over UDP with separate source addresses, but it is still one host and the
loopback interface. It does **not** model Wi-Fi radio behaviour, independent kernels,
Android networking, Wi-Fi Direct, interference, or a physical attacker. Only a test on
two physically separate devices can establish those properties.
