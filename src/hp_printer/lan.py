"""Trust the lab printer's private CA only for its wired HTTPS address."""

import ssl
from importlib.resources import files

import httpx

LAN_GATEWAY_URL = "https://192.168.5.200:8875"


def lan_transports(*, asynchronous=False):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    certificate = files("hp_printer").joinpath("printer-lan-ca.pem").read_text(encoding="ascii")
    context.load_verify_locations(cadata=certificate)
    transport = httpx.AsyncHTTPTransport if asynchronous else httpx.HTTPTransport
    return {LAN_GATEWAY_URL: transport(verify=context, trust_env=False)}
