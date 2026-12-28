// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// The standard Web Bluetooth API, for a noodlet allowed bluetooth. The app has the radio, asks the
// person which device, and answers what this sends.
(() => {
  const send = async body => {
    try {
      return await window.webkit.messageHandlers.noodle.postMessage({operation: 'bluetooth', ...body, ...(typeof noodleToken == 'string' ? {token: noodleToken} : {})});
    } catch (error) {
      const [, name, message] = /^(?:Error: )?(\w+Error): ([^]*)$/.exec(String(error?.message ?? error)) ?? [, 'NetworkError', String(error?.message ?? error)];
      throw new DOMException(message, name);
    }
  };
  const encode = data => {
    const bytes = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
    if (bytes.length > 512) throw new DOMException('A value can be at most 512 bytes.', 'InvalidModificationError');
    return btoa(String.fromCharCode(...bytes));
  };
  const decode = text => new DataView(Uint8Array.from(atob(text), c => c.charCodeAt(0)).buffer);

  const services = {generic_access: 0x1800, generic_attribute: 0x1801, immediate_alert: 0x1802, link_loss: 0x1803, tx_power: 0x1804,
    current_time: 0x1805, glucose: 0x1808, health_thermometer: 0x1809, device_information: 0x180a, heart_rate: 0x180d,
    battery_service: 0x180f, blood_pressure: 0x1810, human_interface_device: 0x1812, running_speed_and_cadence: 0x1814,
    automation_io: 0x1815, cycling_speed_and_cadence: 0x1816, cycling_power: 0x1818, location_and_navigation: 0x1819,
    environmental_sensing: 0x181a, body_composition: 0x181b, user_data: 0x181c, weight_scale: 0x181d,
    pulse_oximeter: 0x1822, fitness_machine: 0x1826};
  const characteristics = {'gap.device_name': 0x2a00, 'gap.appearance': 0x2a01, alert_level: 0x2a06, tx_power_level: 0x2a07,
    battery_level: 0x2a19, temperature_measurement: 0x2a1c, system_id: 0x2a23, model_number_string: 0x2a24,
    firmware_revision_string: 0x2a26, hardware_revision_string: 0x2a27, software_revision_string: 0x2a28,
    manufacturer_name_string: 0x2a29, current_time: 0x2a2b, blood_pressure_measurement: 0x2a35, heart_rate_measurement: 0x2a37,
    body_sensor_location: 0x2a38, heart_rate_control_point: 0x2a39, rsc_measurement: 0x2a53, csc_measurement: 0x2a5b,
    csc_feature: 0x2a5c, sensor_location: 0x2a5d, cycling_power_measurement: 0x2a63, cycling_power_feature: 0x2a65,
    elevation: 0x2a6c, pressure: 0x2a6d, temperature: 0x2a6e, humidity: 0x2a6f, body_composition_measurement: 0x2a9c,
    weight_measurement: 0x2a9d, indoor_bike_data: 0x2ad2, fitness_machine_control_point: 0x2ad9};
  const canonicalUUID = alias => (alias >>> 0).toString(16).padStart(8, '0') + '-0000-1000-8000-00805f9b34fb';
  const uuid = (names, kind) => name => {
    if (typeof name == 'number') return canonicalUUID(name);
    const text = String(name);
    if (Object.hasOwn(names, text)) return canonicalUUID(names[text]);
    if (/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(text)) return text;
    throw new TypeError(`Unknown ${kind} ${text}. Use its 16-bit number, or its full UUID in lower case.`);
  };
  const getService = uuid(services, 'service'), getCharacteristic = uuid(characteristics, 'characteristic');

  /// An event target whose on… property holds one listener, as the browser's own do.
  const handler = (type, name) => {
    const listeners = new WeakMap();
    Object.defineProperty(type.prototype, 'on' + name, {
      get() { return listeners.get(this) ?? null; },
      set(listener) {
        if (listeners.has(this)) this.removeEventListener(name, listeners.get(this));
        listeners.delete(this);
        if (typeof listener == 'function') { listeners.set(this, listener); this.addEventListener(name, listener); }
      }
    });
  };
  // Kept by what the app calls them, so the page gets the same object, with its listeners, each time.
  const devices = new Map(), known = new Map();

  class BluetoothRemoteGATTCharacteristic extends EventTarget {
    #id;
    constructor(id, service, info) {
      super();
      this.#id = id;
      this.service = service;
      this.uuid = info.uuid;
      this.properties = Object.freeze(Object.fromEntries(['broadcast', 'read', 'writeWithoutResponse', 'write', 'notify', 'indicate',
        'authenticatedSignedWrites', 'reliableWrite', 'writableAuxiliaries'].map(name => [name, info.properties.includes(name)])));
      this.value = null;
    }
    async readValue() {
      this.value = decode(await send({action: 'read', characteristic: this.#id}));
      return this.value;
    }
    async #write(value, response) { await send({action: 'write', characteristic: this.#id, value: encode(value), response}); }
    writeValue(value) { return this.#write(value, this.properties.write); }
    writeValueWithResponse(value) { return this.#write(value, true); }
    writeValueWithoutResponse(value) { return this.#write(value, false); }
    async startNotifications() { await send({action: 'notify', characteristic: this.#id, on: true}); return this; }
    async stopNotifications() { await send({action: 'notify', characteristic: this.#id, on: false}); return this; }
    async getDescriptor() { throw new DOMException('Descriptors are not available here.', 'NotSupportedError'); }
    async getDescriptors() { throw new DOMException('Descriptors are not available here.', 'NotSupportedError'); }
  }
  handler(BluetoothRemoteGATTCharacteristic, 'characteristicvaluechanged');

  class BluetoothRemoteGATTService extends EventTarget {
    #id;
    constructor(id, device, info) {
      super();
      this.#id = id;
      this.device = device;
      this.uuid = info.uuid;
      this.isPrimary = true;
    }
    async #find(name) {
      const wanted = name === undefined ? null : getCharacteristic(name);
      const found = await send({action: 'characteristics', service: this.#id, uuid: wanted});
      if (!found.length) throw new DOMException(`No characteristic ${wanted ?? ''} in this service.`, 'NotFoundError');
      return found.map(info => {
        if (!known.has(info.id)) known.set(info.id, new BluetoothRemoteGATTCharacteristic(info.id, this, info));
        return known.get(info.id);
      });
    }
    async getCharacteristic(name) { return (await this.#find(getCharacteristic(name)))[0]; }
    getCharacteristics(name) { return this.#find(name); }
  }

  class BluetoothRemoteGATTServer {
    #id;
    constructor(id, device) { this.#id = id; this.device = device; this.connected = false; }
    async connect() {
      await send({action: 'connect', device: this.#id});
      this.connected = true;
      return this;
    }
    disconnect() {
      // Also ends an attempt still under way.
      this.connected = false;
      send({action: 'disconnect', device: this.#id}).catch(() => {});
    }
    async #find(name) {
      const wanted = name === undefined ? null : getService(name);
      const found = await send({action: 'services', device: this.#id, uuid: wanted});
      if (!found.length) throw new DOMException(`No service ${wanted ?? ''} on this device.`, 'NotFoundError');
      return found.map(info => {
        if (!known.has(info.id)) known.set(info.id, new BluetoothRemoteGATTService(info.id, this.device, info));
        return known.get(info.id);
      });
    }
    async getPrimaryService(name) { return (await this.#find(getService(name)))[0]; }
    getPrimaryServices(name) { return this.#find(name); }
  }

  class BluetoothDevice extends EventTarget {
    constructor(info) {
      super();
      this.id = info.id;
      this.name = info.name ?? undefined;
      this.gatt = new BluetoothRemoteGATTServer(info.id, this);
    }
    async forget() {
      this.gatt.connected = false;
      devices.delete(this.id);
      await send({action: 'forget', device: this.id});
    }
  }
  handler(BluetoothDevice, 'gattserverdisconnected');

  const filter = given => {
    const wanted = {};
    if (given.services !== undefined) wanted.services = Array.from(given.services, getService);
    if (given.name !== undefined) wanted.name = String(given.name);
    if (given.namePrefix !== undefined) wanted.namePrefix = String(given.namePrefix);
    if (given.manufacturerData !== undefined) wanted.manufacturerData = Array.from(given.manufacturerData, data => {
      if (data.mask !== undefined) throw new DOMException('A mask is not available here.', 'NotSupportedError');
      return {companyIdentifier: Number(data.companyIdentifier), dataPrefix: encode(data.dataPrefix ?? new Uint8Array())};
    });
    if (given.serviceData !== undefined) throw new DOMException('Filtering by service data is not available here.', 'NotSupportedError');
    return wanted;
  };
  class Bluetooth extends EventTarget {
    getAvailability() { return send({action: 'available'}); }
    async getDevices() { return [...devices.values()]; }
    async requestDevice(options = {}) {
      const body = {action: 'request', optionalServices: Array.from(options.optionalServices ?? [], getService)};
      if (options.filters !== undefined) body.filters = Array.from(options.filters, filter);
      if (options.exclusionFilters !== undefined) body.exclusionFilters = Array.from(options.exclusionFilters, filter);
      if (options.acceptAllDevices) body.acceptAllDevices = true;
      if (!navigator.userActivation.isActive) throw new DOMException('Ask for a device from a click.', 'SecurityError');
      const info = await send(body);
      if (!devices.has(info.id)) devices.set(info.id, new BluetoothDevice(info));
      return devices.get(info.id);
    }
  }

  Object.defineProperty(window, '__noodletBluetooth', {value: event => {
    if (event.type == 'value') {
      const characteristic = known.get(event.characteristic);
      if (!characteristic) return;
      characteristic.value = decode(event.value);
      characteristic.dispatchEvent(new Event('characteristicvaluechanged', {bubbles: true}));
    } else if (event.type == 'disconnected') {
      const device = devices.get(event.device);
      if (!device) return;
      device.gatt.connected = false;
      device.dispatchEvent(new Event('gattserverdisconnected', {bubbles: true}));
    }
  }});
  Object.defineProperty(navigator, 'bluetooth', {value: new Bluetooth(), enumerable: true});
  window.BluetoothUUID = Object.freeze({getService, getCharacteristic, canonicalUUID});
  Object.assign(window, {Bluetooth, BluetoothDevice, BluetoothRemoteGATTServer, BluetoothRemoteGATTService, BluetoothRemoteGATTCharacteristic});
})();
