// 样本与 system prompt 的单例存储（rawfile 只读加载一次）
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Sample, SampleFile } from '../model/Types';

class SampleStoreClass {
  samples: Sample[] = [];
  categories: Record<string, string> = {};
  systemPrompt: string = '';
  private loaded: boolean = false;

  async load(ctx: common.Context): Promise<void> {
    if (this.loaded) {
      return;
    }
    const bytes = await ctx.resourceManager.getRawFileContent('samples.json');
    const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
    const file = JSON.parse(text) as SampleFile;
    this.samples = file.samples;
    this.categories = file.categories;
    const promptBytes = await ctx.resourceManager.getRawFileContent('system_prompt.txt');
    this.systemPrompt = util.TextDecoder.create('utf-8').decodeToString(promptBytes);
    this.loaded = true;
  }

  byId(id: string): Sample | undefined {
    return this.samples.find((s: Sample): boolean => s.sample_id === id);
  }

  categoryList(): string[] {
    return Object.keys(this.categories);
  }
}

export const SampleStore = new SampleStoreClass();