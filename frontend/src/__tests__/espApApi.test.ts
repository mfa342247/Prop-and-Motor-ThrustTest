import { afterEach, describe, expect, it, vi } from 'vitest';
import { DEFAULT_ESP_AP_URL, ThrustBackendClient } from '../core/api';

describe('ESP SoftAP API client', () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('uses ws://192.168.4.1:81/ws/device as default SoftAP URL', () => {
    expect(DEFAULT_ESP_AP_URL).toBe('ws://192.168.4.1:81/ws/device');
  });

  it('posts connectEspAp with default URL and disconnectEspAp', async () => {
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        connected: true,
        url: 'ws://192.168.4.1:81/ws/device',
        device_id: 'esp-ap-01',
        last_error: null,
      }),
    });
    vi.stubGlobal('fetch', fetchMock);

    const client = new ThrustBackendClient('http://127.0.0.1:8000');
    const connected = await client.connectEspAp();
    expect(connected.connected).toBe(true);
    expect(connected.url).toBe('ws://192.168.4.1:81/ws/device');
    expect(fetchMock).toHaveBeenNthCalledWith(
      1,
      'http://127.0.0.1:8000/api/v1/sources/esp-ap/connect',
      expect.objectContaining({
        method: 'POST',
        body: JSON.stringify({ url: 'ws://192.168.4.1:81/ws/device' }),
      }),
    );

    fetchMock.mockResolvedValueOnce({
      ok: true,
      json: async () => ({
        connected: false,
        url: 'ws://192.168.4.1:81/ws/device',
        device_id: null,
        last_error: null,
      }),
    });

    const disconnected = await client.disconnectEspAp();
    expect(disconnected.connected).toBe(false);
    expect(fetchMock).toHaveBeenNthCalledWith(
      2,
      'http://127.0.0.1:8000/api/v1/sources/esp-ap/disconnect',
      expect.objectContaining({
        method: 'POST',
      }),
    );
  });
});
