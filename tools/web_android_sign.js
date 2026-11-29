/* global Go, apksigGenerateKey, apksigSign */
importScripts("wasm_exec.js");

// Append a stored asset while preserving the runtime's original ZIP entries,
// local offsets and compression. apksig replaces the old signing metadata.
function embedGameData(apk, data) {
	if (apk.length < 22) throw new Error("Invalid APK ZIP directory.");
	const name = new TextEncoder().encode("assets/OpenHeroes1-data.pck");
	const view = new DataView(apk.buffer, apk.byteOffset, apk.byteLength);
	let end = apk.length - 22;
	while (end >= Math.max(0, apk.length - 65557)) {
		if (view.getUint32(end, true) === 0x06054b50 &&
			end + 22 + view.getUint16(end + 20, true) === apk.length) break;
		end--;
	}
	if (end < Math.max(0, apk.length - 65557)) throw new Error("Invalid APK ZIP directory.");
	const count = view.getUint16(end + 10, true);
	const directory = view.getUint32(end + 16, true);
	const directorySize = view.getUint32(end + 12, true);
	if (view.getUint16(end + 4, true) || view.getUint16(end + 6, true) ||
		count === 65535 || directory + directorySize !== end) {
		throw new Error("Unsupported APK ZIP directory.");
	}

	let localOffset = directory;
	if (directory >= 32 &&
		new TextDecoder().decode(apk.subarray(directory - 16, directory)) === "APK Sig Block 42") {
		const signingSize = view.getBigUint64(directory - 24, true);
		if (signingSize < 24n || signingSize > BigInt(directory - 8)) throw new Error("Invalid APK signature block.");
		localOffset = directory - Number(signingSize) - 8;
		if (view.getBigUint64(localOffset, true) !== signingSize) throw new Error("Invalid APK signature block.");
	}

	const table = Uint32Array.from({length: 256}, (_, value) => {
		for (let bit = 0; bit < 8; bit++) value = (value >>> 1) ^ ((value & 1) ? 0xedb88320 : 0);
		return value;
	});
	let crc = 0xffffffff;
	for (const byte of data) crc = (crc >>> 8) ^ table[(crc ^ byte) & 255];
	crc ^= 0xffffffff;

	// Use a valid local extra field to align the uncompressed asset to 4 bytes.
	const padding = 4 + (4 - (localOffset + 30 + name.length) % 4) % 4;
	const dataOffset = localOffset + 30 + name.length + padding;
	const newDirectory = dataOffset + data.length;
	const newEntry = newDirectory + directorySize;
	const newEnd = newEntry + 46 + name.length;
	if (newEnd > 0xffffffff - 22) throw new Error("APK exceeds its ZIP size limit.");
	const output = new Uint8Array(newEnd + 22);
	const zip = new DataView(output.buffer);
	output.set(apk.subarray(0, localOffset));
	zip.setUint32(localOffset, 0x04034b50, true);
	zip.setUint16(localOffset + 4, 20, true);
	zip.setUint16(localOffset + 12, 33, true);
	zip.setUint32(localOffset + 14, crc, true);
	zip.setUint32(localOffset + 18, data.length, true);
	zip.setUint32(localOffset + 22, data.length, true);
	zip.setUint16(localOffset + 26, name.length, true);
	zip.setUint16(localOffset + 28, padding, true);
	output.set(name, localOffset + 30);
	zip.setUint16(dataOffset - padding, 0xd935, true);
	zip.setUint16(dataOffset - padding + 2, padding - 4, true);
	output.set(data, dataOffset);
	output.set(apk.subarray(directory, end), newDirectory);
	zip.setUint32(newEntry, 0x02014b50, true);
	zip.setUint16(newEntry + 4, 20, true);
	output.set(output.subarray(localOffset + 4, localOffset + 28), newEntry + 6);
	zip.setUint32(newEntry + 42, localOffset, true);
	output.set(name, newEntry + 46);
	zip.setUint32(newEnd, 0x06054b50, true);
	zip.setUint16(newEnd + 8, count + 1, true);
	zip.setUint16(newEnd + 10, count + 1, true);
	zip.setUint32(newEnd + 12, newEnd - newDirectory, true);
	zip.setUint32(newEnd + 16, newDirectory, true);
	return output;
}

const signerReady = (async () => {
	const go = new Go();
	const response = await fetch("apksig.wasm");
	if (!response.ok) throw new Error("The APK signer could not be downloaded.");
	const {instance} = await WebAssembly.instantiate(await response.arrayBuffer(), go.importObject);
	void go.run(instance);
})();

self.onmessage = async ({data: {apk, encodedData, credentials}}) => {
	try {
		await signerReady;
		const decoded = atob(encodedData);
		const pack = new Uint8Array(decoded.length);
		for (let index = 0; index < decoded.length; index++) pack[index] = decoded.charCodeAt(index);
		const unsigned = embedGameData(apk, pack);
		const key = credentials ?? apksigGenerateKey({commonName: "OpenHeroes1 Local Build"});
		if (key.error) throw new Error(key.error);
		const encoder = new TextEncoder();
		const result = apksigSign(unsigned, encoder.encode(key.keyPEM), encoder.encode(key.certPEM), {v1: true, v3: false, align: true});
		if (!result?.signedApk) throw new Error(result?.error || "APK signing failed.");
		self.postMessage({apk: result.signedApk, credentials: key}, [result.signedApk.buffer]);
	} catch (error) {
		self.postMessage({error: error.message || "APK signing failed."});
	}
};
