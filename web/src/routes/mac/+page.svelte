<script lang="ts">
	import Bar from '#lib/ui/Bar.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';

	let { data } = $props();

	function formatBytes(bytes: number | null | undefined): string {
		if (bytes == null) return '–';
		const abs = Math.abs(bytes);
		const sign = bytes < 0 ? '−' : '';
		if (abs >= 1e9) return `${sign}${(abs / 1e9).toFixed(1)} GB`;
		if (abs >= 1e6) return `${sign}${(abs / 1e6).toFixed(1)} MB`;
		if (abs >= 1e3) return `${sign}${(abs / 1e3).toFixed(0)} KB`;
		return `${sign}${abs} B`;
	}

	const sameAge = $derived(data.machineAge.state === 'ok' && data.storageAge.state === 'ok' && data.machineAge.age === data.storageAge.age);
	const maxBytes = $derived(
		Math.max(1, ...(data.storage?.rows ?? []).map((r) => r.bytes))
	);
</script>

<svelte:head><title>Mac · Sjel</title></svelte:head>

<div class="mac-page" data-wide>
	<div class="block">
		<h1>Mac</h1>
		<div class="ages">
			<DataAge of={data.machineAge} />
			{#if !sameAge}<DataAge of={data.storageAge} />{/if}
		</div>
	</div>

	{#if !data.machine && !data.storage}
		<section class="panel">
			<p class="muted">
				No Mac snapshots yet. Push them with <code>web/push-snapshots --mac</code>.
				Stop, Reveal and Uninstall stay on the Mac.
			</p>
		</section>
	{:else}
		<dl class="figures">
			{#if data.storage?.free_bytes != null}
				<div>
					<dt>Free storage</dt>
					<dd>{formatBytes(data.storage.free_bytes)}</dd>
					{#if data.storage.total_bytes != null}<dd class="note">of {formatBytes(data.storage.total_bytes)}</dd>{/if}
				</div>
			{/if}
			{#if data.machine}
				<div><dt>Open ports</dt><dd>{data.machine.ports.length}</dd></div>
				<div><dt>Services</dt><dd>{data.machine.services.length}</dd></div>
				<div><dt>Outdated packages</dt><dd>{data.machine.outdated?.length ?? 'Unknown'}</dd></div>
			{/if}
		</dl>

		<div class="grid-two">
			{#if data.machine}
				<section class="panel block">
					<h2>Open ports</h2>
					{#if data.machine.ports.length}
						<ul class="rows" role="list">
							{#each data.machine.ports as port, i (i)}
								<li class="row">
									<div>
										<span class="name">{port.title}</span>
										<p class="muted small">{port.process} · {port.endpoints.join(', ')}</p>
									</div>
									<span class="facts">
										{#if port.attention}<span class="tag danger">Check</span>{/if}
										<span class="tag">{port.exposure}</span>
									</span>
								</li>
							{/each}
						</ul>
					{:else}
						<p class="muted small">No open ports recorded.</p>
					{/if}
				</section>

				<section class="panel block">
					<h2>Outdated packages</h2>
					{#if data.machine.outdated === null}
						<p class="muted small">Package check unavailable.</p>
					{:else if data.machine.outdated.length}
						<ul class="rows" role="list">
							{#each data.machine.outdated as pkg (pkg.name + pkg.kind)}
								<li class="row">
									<div>
										{#if pkg.page}<a class="name" href={pkg.page}>{pkg.name}</a>{:else}<span class="name">{pkg.name}</span>{/if}
										<p class="muted small">{pkg.kind}{#if !pkg.page && data.inventory}{' · '}Not installed by name{/if}</p>
									</div>
									<span class="facts number">{pkg.current} → <strong>{pkg.latest}</strong></span>
								</li>
							{/each}
						</ul>
					{:else}
						<p class="muted small">All Homebrew packages are up to date.</p>
					{/if}
				</section>

				<section class="panel block">
					<h2>Services</h2>
					{#if data.machine.services.length}
						<ul class="rows" role="list">
							{#each data.machine.services as svc (svc.label)}
								<li class="row">
									<div>
										<span class="name">{svc.title}</span>
										<p class="muted small">{svc.label} · {svc.kind}</p>
									</div>
									<span class="facts">
										{#if svc.attention}<span class="tag danger">Check</span>{/if}
										<span class="tag">{svc.state}</span>
									</span>
								</li>
							{/each}
						</ul>
					{:else}
						<p class="muted small">No background services recorded.</p>
					{/if}
				</section>
			{/if}

			{#if data.storage}
				<section class="panel block">
					<h2>Storage</h2>
					{#if data.storage.rows.length}
						<div class="storage-list">
							{#each data.storage.rows.slice(0, 20) as row (row.label)}
								{const pct = $derived(Math.max(2, (row.bytes / maxBytes) * 100))}
								<div class="storage-row">
									<div class="row tight">
										<span class="small">{row.label}</span>
										<span class="facts number">
											{#if row.delta_bytes != null && row.delta_bytes !== 0}
												<span class="muted">{row.delta_bytes > 0 ? '+' : ''}{formatBytes(row.delta_bytes)}</span>
											{/if}
											<strong>{formatBytes(row.bytes)}</strong>
										</span>
									</div>
									<Bar parts={[{ share: pct }]} />
								</div>
							{/each}
						</div>
					{:else}
						<p class="muted small">No storage rows recorded.</p>
					{/if}
				</section>
			{/if}
		</div>
	{/if}
</div>

<style>
	.mac-page {
		display: grid;
		gap: 1.25rem;
	}
	.ages {
		display: flex;
		flex-wrap: wrap;
		gap: 0.25rem 1rem;
	}
	.grid-two {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(22rem, 100%), 1fr));
		gap: 1rem;
		align-items: start;
	}
	.storage-list {
		display: grid;
		gap: 0.5rem;
	}
	.storage-row {
		display: grid;
		gap: 0.25rem;
	}
</style>
